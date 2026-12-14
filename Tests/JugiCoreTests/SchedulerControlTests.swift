import Foundation
import os
@testable import JugiCore
import Testing

final class FakeLaunchd: Launchctl {
    var loaded: [String: LaunchdEntry] = [:]
    var calls: [String] = []
    var lastEnd: TickEnd? = .exited(0)
    /// Thrown by the call before it changes anything.
    var bootoutFailure: (any Error)?
    var bootstrapFailure: (any Error)?
    var onLoad: (LaunchdEntry) -> Void = { _ in }
    /// Runs when a bootstrap starts, as another `scheduler on` at the same moment could.
    var meanwhile: (URL) -> Void = { _ in }
    /// Runs when a bootout has unloaded what it unloads, just before it returns.
    var afterBootout: () -> Void = {}
    /// What launchctl says when the label is loaded already.
    static let alreadyLoaded = "Bootstrap failed: 5: Input/output error\nTry re-running the command as root for richer errors.\n"

    func bootstrap(_ file: URL) throws {
        calls.append("bootstrap \(file.path)")
        meanwhile(file)
        if let bootstrapFailure { throw bootstrapFailure }
        let entry = try LaunchdEntry(propertyList: Data(contentsOf: file))
        guard loaded[entry.label] == nil else {
            throw LaunchctlError(arguments: ["bootstrap"], status: 5, output: Self.alreadyLoaded)
        }
        loaded[entry.label] = entry
        onLoad(entry)
    }

    func bootout(_ label: String) throws -> Bool {
        calls.append("bootout \(label)")
        if let bootoutFailure { throw bootoutFailure }
        defer { afterBootout() }
        return loaded.removeValue(forKey: label) != nil
    }

    func state(_ label: String) -> LaunchdState {
        loaded[label] == nil ? .notLoaded : .loaded(lastEnd: lastEnd)
    }
}

final class FakeClock {
    var now = utc("2026-12-08T10:00:00Z").addingTimeInterval(0.4)
    var uptime = ContinuousClock.now

    /// What a sleep does: both clocks move on, and a millisecond of real time passes. A child that another test is
    /// starting holds every descriptor of this process until its exec, so a lock that was given back can stay held for
    /// tens of milliseconds, longer than 800 looks without a pause take.
    func pass(_ seconds: TimeInterval) {
        now += seconds
        uptime = uptime.advanced(by: .seconds(seconds))
        usleep(1000)
    }
}

struct SchedulerMachine {
    let folder: URL
    let launchd = FakeLaunchd()
    let clock = FakeClock()
    var userHome: URL { folder.appending(component: "user", directoryHint: .isDirectory) }
    var store: Store { Store(home: folder.appending(component: "home", directoryHint: .isDirectory)) }
    var program: String { folder.appending(path: "bin/jugi").path }
    var oldProgram: String { folder.appending(path: "old/bin/jugi").path }
    var label: String { LaunchdEntry.label(home: store.home, userHome: userHome) }
    var file: URL { LaunchdEntry.file(home: store.home, userHome: userHome) }

    init(_ folder: URL, ticksWhenLoaded: Bool = true) throws {
        self.folder = folder
        for path in [program, oldProgram] { try executable(shell: "exit 0", at: URL(fileURLWithPath: path)) }
        let (store, clock) = (store, clock)
        if ticksWhenLoaded {
            launchd.onLoad = { entry in Self.tick(entry.environment, entry.program, store, at: clock.now.addingTimeInterval(0.3)) }
        }
    }

    /// The tick that launchd starts for an entry: its program, with the entry's environment. A person's tick has the
    /// environment of the person's shell.
    static func tick(_ environment: [String: String], _ program: String, _ store: Store, at time: Date) {
        guard isExecutableFile(program) else { return }
        _ = Tick(store: store, now: time, calendar: utcCalendar, program: program, environment: environment) { _ in 0 }.run { _ in }
    }

    var control: SchedulerControl {
        let clock = clock
        var control = SchedulerControl(store: store, userHome: userHome, launchctl: launchd, clock: { clock.now }, sleep: { clock.pass($0) })
        control.uptime = { clock.uptime }
        return control
    }

    var fileProgram: String? { (try? store.launchdEntry(userHome: userHome))?.program }

    var fileExists: Bool { FileManager.default.fileExists(atPath: file.path) }
}

enum StartingState: String, CaseIterable, CustomTestStringConvertible, Sendable {
    case absent, loaded, loadedWithAnOldProgram, fileButNotLoaded, loadedButNoFile

    var testDescription: String { rawValue }

    func prepare(_ machine: SchedulerMachine) throws {
        switch self {
        case .absent: break
        case .loaded: _ = try machine.control.turnOn(program: machine.program)
        case .loadedWithAnOldProgram: _ = try machine.control.turnOn(program: machine.oldProgram)
        case .fileButNotLoaded:
            _ = try machine.control.turnOn(program: machine.oldProgram)
            machine.launchd.loaded = [:]
        case .loadedButNoFile:
            _ = try machine.control.turnOn(program: machine.oldProgram)
            try FileManager.default.removeItem(at: machine.file)
        }
        machine.launchd.calls = []
        machine.clock.now += 120
    }
}

@Test(arguments: StartingState.allCases)
func schedulerOnEndsWithOneLoadedEntryThatRunsTheProgram(_ state: StartingState) throws {
    try withTemporaryFolder { folder in
        let machine = try SchedulerMachine(folder)
        try state.prepare(machine)
        let loadedAt = machine.clock.now

        let result = try machine.control.turnOn(program: machine.program)

        #expect(machine.launchd.calls == ["bootout \(machine.label)", "bootstrap \(machine.file.path)"])
        #expect(machine.launchd.loaded.keys.sorted() == [machine.label])
        #expect(machine.launchd.loaded[machine.label]?.program == machine.program)
        #expect(machine.fileProgram == machine.program)
        #expect(result == .ticked(loadedAt.addingTimeInterval(0.3).wholeSeconds, program: machine.program))
        #expect(machine.control.check().passed)
    }
}

@Test(arguments: StartingState.allCases)
func schedulerOffLeavesNoEntryLoadedAndNoFile(_ state: StartingState) throws {
    try withTemporaryFolder { folder in
        let machine = try SchedulerMachine(folder)
        try state.prepare(machine)

        let removed = try machine.control.turnOff()

        #expect(machine.launchd.calls == ["bootout \(machine.label)"])
        #expect(machine.launchd.loaded.isEmpty)
        #expect(!machine.fileExists)
        #expect(removed == (state != .absent))
        #expect(machine.control.check().health == .off)
    }
}

@Test func schedulerOnCreatesTheHomeAndSchedulerFoldersWithMode0700BeforeItLoadsTheEntry() throws {
    try withTemporaryFolder { folder in
        let machine = try SchedulerMachine(folder)
        let folders = [machine.store.home.path, machine.store.home.appending(component: "scheduler").path]
        var modesAtLoad: [Int?] = []
        machine.launchd.onLoad = { _ in
            modesAtLoad = folders.map { (try? FileManager.default.attributesOfItem(atPath: $0))?[.posixPermissions] as? Int }
        }
        _ = try machine.control.turnOn(program: machine.program)
        #expect(modesAtLoad == [0o700, 0o700])
    }
}

@Test func schedulerOffKeepsTheEntryFileWhileLaunchdCannotUnloadTheEntry() throws {
    try withTemporaryFolder { folder in
        let machine = try SchedulerMachine(folder)
        _ = try machine.control.turnOn(program: machine.program)
        let failure = LaunchctlError(arguments: ["bootout"], status: 5, output: "Boot-out failed: 5: Input/output error")
        machine.launchd.bootoutFailure = failure

        #expect(throws: failure) { try machine.control.turnOff() }
        #expect(machine.fileExists)
        #expect(machine.launchd.loaded.keys.sorted() == [machine.label])
    }
}

@Test func schedulerOnSaysSoWhenNoTickRunsAfterTheLoad() throws {
    try withTemporaryFolder { folder in
        let machine = try SchedulerMachine(folder, ticksWhenLoaded: false)
        try machine.store.writeHeartbeat(now: machine.clock.now.addingTimeInterval(-1))
        let start = machine.clock.uptime

        #expect(try machine.control.turnOn(program: machine.program) == .noTick)
        #expect(start.duration(to: machine.clock.uptime) >= .seconds(10))
        #expect(machine.launchd.loaded.keys.sorted() == [machine.label])
    }
}

/// A heartbeat that the entry before wrote in the second of the load, and one that holds a time ahead of the clock.
@Test(arguments: [0.0, 3600])
func schedulerOnReportsNoTickWhenTheEntryThatItLoadedWritesNoHeartbeat(heartbeatAfterNow: TimeInterval) throws {
    try withTemporaryFolder { folder in
        let machine = try SchedulerMachine(folder)
        _ = try machine.control.turnOn(program: machine.program)
        try machine.store.writeHeartbeat(now: machine.clock.now.addingTimeInterval(heartbeatAfterNow))
        machine.launchd.onLoad = { _ in }

        #expect(try machine.control.turnOn(program: machine.oldProgram) == .noTick)
        #expect(machine.launchd.loaded[machine.label]?.program == machine.oldProgram)
    }
}

@Test func schedulerOnReportsTheTickOfTheEntryThatItLoadedAtTheFirstLookAfterTheTick() throws {
    try withTemporaryFolder { folder in
        let machine = try SchedulerMachine(folder)
        _ = try machine.control.turnOn(program: machine.program)
        let before = try #require(machine.store.heartbeat())
        machine.launchd.onLoad = { _ in }
        let (launchd, store, clock, label) = (machine.launchd, machine.store, machine.clock, machine.label)
        var sleeps: [TimeInterval] = []
        var control = machine.control
        control.sleep = { seconds in
            // The tick of the new entry writes the same second as the tick of the entry before.
            if sleeps.isEmpty, let entry = launchd.loaded[label] { SchedulerMachine.tick(entry.environment, entry.program, store, at: before) }
            sleeps.append(seconds)
            clock.pass(seconds)
        }

        #expect(try control.turnOn(program: machine.oldProgram) == .ticked(before, program: machine.oldProgram))
        #expect(sleeps == [0.05], "on looked again 0.05 s after the load and found the new heartbeat")
    }
}

/// While this call loads its entry, which never ticks, another tick writes the heartbeat: the tick of the entry before,
/// which launchd started just before the unload and which ends just after it, or a jugi tick that a person runs.
@Test(arguments: ["the entry before", "a person"])
func schedulerOnCountsOnlyATickOfTheEntryThatItLoaded(otherTick: String) throws {
    try withTemporaryFolder { folder in
        let machine = try SchedulerMachine(folder)
        _ = try machine.control.turnOn(program: machine.program)
        let (launchd, store, clock) = (machine.launchd, machine.store, machine.clock)
        let environment = otherTick == "a person" ? ["LANG": "C"] : try #require(launchd.loaded[machine.label]).environment
        clock.now += 120
        let otherTickAt = clock.now
        launchd.onLoad = { _ in }
        launchd.meanwhile = { _ in SchedulerMachine.tick(environment, machine.program, store, at: otherTickAt) }

        #expect(try machine.control.turnOn(program: machine.oldProgram) == .noTick)
        #expect(store.heartbeat() == otherTickAt.wholeSeconds, "the other tick wrote the heartbeat")
    }
}

/// A jugi started as ../bin/jugi, or given so with --program, would depend on the folder that the dots pass through.
@Test func schedulerOnStoresTheProgramWithoutDotsWhenThatNamesTheSameFile() throws {
    try withTemporaryFolder { folder in
        let machine = try SchedulerMachine(folder)
        try FileManager.default.createDirectory(at: folder.appending(component: "other"), withIntermediateDirectories: true)
        // Through link, .. leads to elsewhere, which holds another jugi.
        try FileManager.default.createDirectory(at: folder.appending(path: "elsewhere/inner"), withIntermediateDirectories: true)
        try executable(shell: "exit 0", at: folder.appending(path: "elsewhere/bin/jugi"))
        try FileManager.default.createSymbolicLink(at: folder.appending(component: "link"), withDestinationURL: folder.appending(path: "elsewhere/inner"))

        let tickedAt = machine.clock.now.addingTimeInterval(0.3).wholeSeconds
        #expect(try machine.control.turnOn(program: folder.path + "/other/.././bin//jugi") == .ticked(tickedAt, program: machine.program))
        #expect(machine.fileProgram == machine.program)

        let throughLink = folder.path + "/link/../bin/jugi"
        _ = try machine.control.turnOn(program: throughLink)
        #expect(machine.fileProgram == throughLink, "without the dots, the path would name the other jugi")
    }
}

@Test func schedulerOnRefusesAProgramThatCannotRunAndChangesNothing() throws {
    try withTemporaryFolder { folder in
        let machine = try SchedulerMachine(folder)
        for program in [folder.appending(path: "bin/missing").path, "bin/jugi", folder.appending(path: "bin").path] {
            #expect(throws: SchedulerError.programNotExecutable(program)) { try machine.control.turnOn(program: program) }
        }
        #expect(machine.launchd.calls.isEmpty)
        #expect(!machine.fileExists)
    }
}

@Test func theCheckAddsNotLoadedToWhatTheFilesSay() throws {
    try withTemporaryFolder { folder in
        let machine = try SchedulerMachine(folder)
        #expect(machine.control.check().health == .off)
        #expect(!machine.control.check().passed)

        _ = try machine.control.turnOn(program: machine.program)
        let healthy = machine.control.check()
        #expect(healthy == SchedulerCheck(
            label: machine.label, file: machine.file.path, health: .ok, launchd: .loaded(lastEnd: .exited(0)),
            program: machine.program, heartbeat: machine.store.heartbeat()
        ))
        #expect(healthy.passed)

        machine.launchd.lastEnd = .exited(1)
        #expect(!machine.control.check().passed, "the last tick reported a problem")
        machine.launchd.lastEnd = .signal(6, name: "Abort trap")
        #expect(!machine.control.check().passed, "a signal ended the last tick")
        machine.launchd.lastEnd = nil
        #expect(machine.control.check().passed, "no tick has ended since the load")

        machine.launchd.loaded = [:]
        #expect(machine.control.check().health == .broken([.notLoaded]))
        machine.clock.now += 600
        #expect(machine.control.check().health == .broken([.heartbeatStale(last: machine.store.heartbeat()), .notLoaded]))
    }
}

/// A `launchctl` that writes its pid to `pids`, then runs `body`.
private func fakeLaunchctl(
    in folder: URL, limit: Duration = .seconds(1), children: RunningChildren? = nil, _ body: String
) throws -> (launchctl: SystemLaunchctl, pids: URL) {
    let pids = folder.appending(component: "pids")
    let url = folder.appending(component: "launchctl")
    try executable(shell: "[ \"$1\" = warm-up ] && exit 0\necho $$ >> \(pids.path)\n" + body, at: url)
    // macOS checks a new executable the first time it runs, which took 9 seconds under load.
    let warmUp = try Process.run(url, arguments: ["warm-up"])
    warmUp.waitUntilExit()
    return (SystemLaunchctl(executable: url.path, limit: limit, children: children), pids)
}

private func pids(in file: URL) throws -> [Int32] {
    try String(contentsOf: file, encoding: .utf8).split(separator: "\n").compactMap { Int32($0) }
}

@Test func aLaunchctlThatNeverAnswersIsStoppedAtItsTimeLimit() throws {
    try withTemporaryFolder { folder in
        let (launchctl, pidFile) = try fakeLaunchctl(in: folder, "exec /bin/sleep 60")
        let label = "io.github.dc7303.jugi.tick.0f3c2a51"
        let entry = folder.appending(component: "entry.plist")
        func timeLimit(_ arguments: String...) -> LaunchctlTimeout { LaunchctlTimeout(arguments: arguments, limit: .seconds(1)) }
        var took: [TimeInterval] = []
        func timed<T>(_ call: () throws -> T) rethrows -> T {
            let start = Date()
            defer { took.append(Date().timeIntervalSince(start)) }
            return try call()
        }

        #expect(timed { launchctl.state(label) } == .unknown("launchctl print gui/\(getuid())/\(label) did not answer within 1 second, so jugi stopped it."))
        #expect(throws: timeLimit("bootstrap", "gui/\(getuid())", entry.path)) { try timed { try launchctl.bootstrap(entry) } }
        #expect(throws: timeLimit("bootout", "gui/\(getuid())/\(label)")) { try timed { try launchctl.bootout(label) } }

        #expect(took.count == 3 && took.allSatisfy { $0 < 20 }, "each call ends soon after its 1-second limit, not after 60 seconds: \(took)")
        let stopped = try pids(in: pidFile)
        #expect(stopped.count == 3)
        for pid in stopped { #expect(processEnds(pid), "jugi ended the launchctl that did not answer") }
    }
}

@Test func aLaunchctlWhoseChildKeepsTheOutputOpenIsReadWithoutWaitingForThatChild() throws {
    try withTemporaryFolder { folder in
        let (launchctl, pidFile) = try fakeLaunchctl(in: folder, """
            /bin/sleep 60 &
            echo $! >> \(folder.appending(component: "pids").path)
            printf 'state = running\\n\\tlast exit code = 0\\n'
            """)
        let start = Date()
        #expect(launchctl.state("io.github.dc7303.jugi.tick.0f3c2a51") == .loaded(lastEnd: .exited(0)))
        #expect(Date().timeIntervalSince(start) < 20, "the answer came when launchctl exited, not when its child closed the output")
        for pid in try pids(in: pidFile) { #expect(processEnds(pid)) }
    }
}

/// The menu bar app asks launchd while it runs, and stops the launchctl it waits for when it quits, with all that it
/// started, so that none outlives the app, also one that ignores SIGTERM. It starts none after.
@Test func stoppingTheRunningChildrenEndsALaunchctlThatHasNotAnsweredAndRefusesTheNextCall() throws {
    try withTemporaryFolder { folder in
        let children = RunningChildren()
        let (launchctl, pidFile) = try fakeLaunchctl(in: folder, limit: .seconds(30), children: children, """
            trap '' TERM
            /bin/sleep 60 &
            echo $! >> \(folder.appending(component: "pids").path)
            wait
            """)
        let label = "io.github.dc7303.jugi.tick.0f3c2a51"
        let answer = OSAllocatedUnfairLock<LaunchdState?>(initialState: nil)
        let answered = DispatchSemaphore(value: 0)
        Thread.detachNewThread { [launchctl] in
            let state = launchctl.state(label)
            answer.withLock { $0 = state }
            answered.signal()
        }
        var started: [Int32] = []
        for _ in 0..<2000 where started.count < 2 {
            started = (try? pids(in: pidFile)) ?? []
            usleep(10_000)
        }
        #expect(started.count == 2, "launchctl and its child started")

        children.stopAll()
        for pid in started { #expect(processEnds(pid), "the app's quit ended launchctl and its child") }
        #expect(answered.wait(timeout: .now() + 20) == .success, "the call ended at the stop, not at its 30-second limit")
        if case .unknown = answer.withLock({ $0 }) {} else { Issue.record("a stopped call gives no answer: \(String(describing: answer.withLock { $0 }))") }

        let refused = launchctl.state(label)
        if case .unknown = refused {} else { Issue.record("a call after the stop gives no answer: \(refused)") }
        #expect(try pids(in: pidFile) == started, "the call after the stop started no launchctl")
    }
}

/// launchctl prints how the last tick ended: its exit code, or the signal that ended it, as when the tick crashed. A
/// tick that a signal ended fails the check, and the JSON names the signal.
@Test func aLastTickThatASignalEndedFailsTheCheck() throws {
    try withTemporaryFolder { folder in
        let machine = try SchedulerMachine(folder)
        _ = try machine.control.turnOn(program: machine.program)
        var control = machine.control
        control.launchctl = try fakeLaunchctl(in: folder, "printf 'state = not running\\n\\truns = 2\\n\\tlast terminating signal = Abort trap: 6\\n'").launchctl

        let check = control.check()

        #expect(check.health == .ok)
        #expect(!check.passed, "the last tick did not end by itself")
        #expect(check.launchd.json.serialized(expandedLevels: 0) == #"{"kind": "loaded", "lastExitCode": null, "lastSignal": 6}"#)
    }
}

@Test(arguments: ["bootout", "bootstrap"])
func schedulerOnThatLaunchctlStopsLeavesAStateThatStatusDescribesAndOnOrOffRepairs(stoppedCall: String) throws {
    for repair in ["on", "off"] {
        try withTemporaryFolder { folder in
            let machine = try SchedulerMachine(folder)
            _ = try machine.control.turnOn(program: machine.oldProgram)
            let limit = LaunchctlTimeout(arguments: [stoppedCall], limit: .seconds(10))
            if stoppedCall == "bootout" { machine.launchd.bootoutFailure = limit } else { machine.launchd.bootstrapFailure = limit }

            #expect(throws: limit) { try machine.control.turnOn(program: machine.program) }
            let check = machine.control.check()
            if let loaded = machine.launchd.loaded[machine.label] {
                #expect(check.program == loaded.program, "status names the program that launchd runs")
            } else {
                #expect(!check.passed)
                #expect(check.launchd == .notLoaded)
            }

            machine.launchd.bootoutFailure = nil
            machine.launchd.bootstrapFailure = nil
            if repair == "on" {
                _ = try machine.control.turnOn(program: machine.program)
                #expect(machine.launchd.loaded[machine.label]?.program == machine.program)
                #expect(machine.control.check().passed)
            } else {
                _ = try machine.control.turnOff()
                #expect(machine.launchd.loaded.isEmpty)
                #expect(!machine.fileExists)
            }
        }
    }
}

/// Runs `body` on a thread of its own, and returns a wait for its result.
private func onAnotherThread(_ body: @escaping () -> String) -> () -> String? {
    final class Call: @unchecked Sendable {
        let body: () -> String
        var result: String?
        let done = DispatchSemaphore(value: 0)
        init(_ body: @escaping () -> String) { self.body = body }
    }
    let call = Call(body)
    Thread { call.result = call.body(); call.done.signal() }.start()
    return { call.done.wait(timeout: .now() + 60) == .success ? call.result : nil }
}

private func outcome(_ body: () throws -> Any) -> String {
    do { return "\(try body())" } catch { return "\(error)" }
}

/// A second `scheduler on` or `off` for the home starts while the first `on` loads its entry, at the moment that is
/// worst for it: when the second does not wait, it unloads nothing before the first loads, and writes or deletes the
/// entry file after.
@Test(arguments: ["on", "off"])
func schedulerOnAndASecondOnOrOffOfTheHomeTakeTurns(second: String) throws {
    try withTemporaryFolder { folder in
        let machine = try SchedulerMachine(folder)
        let launchd = machine.launchd
        // The second call has got as far as launchctl, or waits for the first.
        let started = DispatchSemaphore(value: 0)
        let firstLoaded = DispatchSemaphore(value: 0)
        let tick = launchd.onLoad
        launchd.onLoad = { entry in
            tick(entry)
            firstLoaded.signal()
        }
        var other = machine.control
        other.clock = Date.init
        other.uptime = { .now }
        other.sleep = { _ in
            started.signal()
            usleep(1000)
        }
        var secondResult: () -> String? = { nil }
        launchd.meanwhile = { _ in
            launchd.meanwhile = { _ in }
            launchd.afterBootout = {
                started.signal()
                _ = firstLoaded.wait(timeout: .now() + 10)
            }
            secondResult = onAnotherThread {
                outcome { second == "on" ? "\(try other.turnOn(program: machine.oldProgram))" : "\(try other.turnOff())" }
            }
            _ = started.wait(timeout: .now() + 10)
        }

        let first = try machine.control.turnOn(program: machine.program)

        let secondOutcome = secondResult()
        let entryFile = try machine.store.launchdEntry(userHome: machine.userHome)
        #expect(launchd.loaded[machine.label] == entryFile, "launchd runs the entry that the file holds")
        #expect(first == .ticked(machine.clock.now.addingTimeInterval(0.3).wholeSeconds, program: machine.program))
        if second == "on" {
            #expect(entryFile?.program == machine.oldProgram, "the second on ended last, so its entry stays")
            #expect(secondOutcome?.hasPrefix("ticked") == true, "\(secondOutcome ?? "no end")")
        } else {
            #expect(entryFile == nil, "the off ended last, so no entry stays")
            #expect(secondOutcome == "true")
        }
    }
}

/// The first `on` holds the lock until the tick of its entry comes, here at its third look. A second `on` or `off` of
/// the home that starts while the first waits for that tick waits for it, says so, and ends last.
@Test(arguments: ["on", "off"])
func aSecondCallWaitsWhileTheFirstOnWaitsForItsTick(second: String) throws {
    try withTemporaryFolder { folder in
        let machine = try SchedulerMachine(folder, ticksWhenLoaded: false)
        let (launchd, store, clock, label) = (machine.launchd, machine.store, machine.clock, machine.label)
        // Only the entry that the second call loads ticks at once.
        var loads = 0
        launchd.onLoad = { entry in
            loads += 1
            if loads > 1 { SchedulerMachine.tick(entry.environment, entry.program, store, at: clock.now.addingTimeInterval(0.3)) }
        }
        var other = machine.control
        (other.clock, other.uptime, other.sleep) = (Date.init, { .now }, { _ in usleep(1000) })
        let waitsOrEnds = DispatchSemaphore(value: 0)
        var said: [String] = []
        other.onWait = {
            said.append($0)
            waitsOrEnds.signal()
        }
        var secondResult: () -> String? = { nil }
        var looks = 0
        var callsWhileTheFirstWaited: [String] = []
        var control = machine.control
        let sleep = control.sleep
        control.sleep = { seconds in
            looks += 1
            if looks == 1 {
                secondResult = onAnotherThread {
                    defer { waitsOrEnds.signal() }
                    return outcome { second == "on" ? "\(try other.turnOn(program: machine.oldProgram))" : "\(try other.turnOff())" }
                }
                _ = waitsOrEnds.wait(timeout: .now() + 10)
            }
            if looks == 3 {
                callsWhileTheFirstWaited = launchd.calls
                // launchd starts the tick of the entry that it has loaded.
                if let entry = launchd.loaded[label] { SchedulerMachine.tick(entry.environment, entry.program, store, at: clock.now) }
            }
            sleep(seconds)
        }

        let first = outcome { try control.turnOn(program: machine.program) }
        let secondOutcome = secondResult()

        #expect(first.hasPrefix("ticked") && first.hasSuffix("program: \"\(machine.program)\")"), "\(first)")
        #expect(callsWhileTheFirstWaited == ["bootout \(label)", "bootstrap \(machine.file.path)"])
        #expect(said == ["Waiting up to 40 seconds for another jugi scheduler on or off of this home to end."])
        let entryFile = try store.launchdEntry(userHome: machine.userHome)
        #expect(launchd.loaded[label] == entryFile, "launchd runs the entry that the file holds")
        if second == "on" {
            #expect(entryFile?.program == machine.oldProgram, "the second on ended last, so its entry stays")
            #expect(secondOutcome?.hasPrefix("ticked") == true, "\(secondOutcome ?? "no end")")
        } else {
            #expect(entryFile == nil, "the off ended last, so no entry stays")
            #expect(secondOutcome == "true")
        }
    }
}

/// What can keep `on` from taking its lock in a home whose entry is loaded.
enum LockCause: String, CaseIterable, CustomTestStringConvertible, Sendable {
    case lockIsAFolder, lockIsALinkToAFileOutside, lockIsALinkToNothing, lockCannotBeOpened, lockIsANamedPipe,
        lockIsALinkInAFolderThatCannotBeWritten, folderCannotBeWritten, folderIsALinkToNothing, folderIsAFile,
        lockIsAFolderBehindALinkToAWritableFolder, folderIsALinkToAFileSystemWithoutLocks

    var testDescription: String { rawValue }
}

/// The names below `folder`, with the mode and the contents or link target of each, to show that nothing there changed.
private func snapshot(_ folder: URL) -> [String] {
    let files = FileManager.default
    return (files.subpaths(atPath: folder.path) ?? []).sorted().map { name in
        let path = folder.path + "/" + name
        let mode = (try? files.attributesOfItem(atPath: path))?[.posixPermissions] as? Int ?? -1
        let content = (try? files.destinationOfSymbolicLink(atPath: path)) ?? (try? String(contentsOfFile: path, encoding: .utf8)) ?? ""
        return "\(name) \(String(mode, radix: 8)) \(content)"
    }
}

/// Each cause gets its own fix, and doing exactly what the fix says lets `on` take the lock. No fix changes a file
/// outside the home, also through a link: the outside file keeps its mode, and the missing path stays missing. The one
/// exception is jugi's own `.lock` in the folder that a `scheduler/` link leads to.
@Test(arguments: LockCause.allCases)
func schedulerOnThatCannotLockSaysWhyWithAFixThatWorksWhenFollowed(_ cause: LockCause) throws {
    try withTemporaryFolder { folder in
        let machine = try SchedulerMachine(folder)
        _ = try machine.control.turnOn(program: machine.oldProgram)
        machine.launchd.calls = []
        var control = machine.control
        let files = FileManager.default
        let scheduler = machine.store.home.appending(component: "scheduler").path
        let lock = scheduler + "/.lock"
        let outside = folder.appending(component: "outside")
        let outsideFile = outside.appending(component: "file").path
        let missing = outside.appending(component: "missing").path
        try write("not jugi's", to: URL(fileURLWithPath: outsideFile))
        try files.setAttributes([.posixPermissions: 0o644], ofItemAtPath: outsideFile)
        let before = snapshot(outside)
        defer { try? files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: scheduler) }
        func replaceLock(_ make: () throws -> Void) throws {
            try files.removeItem(atPath: lock)
            try make()
        }
        let unchanged = "jugi scheduler on and off of one home take turns through this lock, so this command left the launchd entry as it was."
        let (problem, fix): (String, String)
        let follow: () throws -> Void
        switch cause {
        case .lockIsAFolder:
            try replaceLock { try files.createDirectory(atPath: lock + "/inside", withIntermediateDirectories: true) }
            (problem, fix) = ("jugi cannot lock \(lock), because it is a folder.", "Delete \(lock), then run jugi scheduler on again.")
            follow = { try files.removeItem(atPath: lock) }
        case .lockIsALinkToAFileOutside, .lockIsALinkToNothing:
            try replaceLock { try files.createSymbolicLink(atPath: lock, withDestinationPath: cause == .lockIsALinkToNothing ? missing : outsideFile) }
            (problem, fix) = ("jugi cannot lock \(lock), because it is a symbolic link, which jugi does not follow there.", "Delete \(lock), then run jugi scheduler on again.")
            follow = { try files.removeItem(atPath: lock) }
        case .lockCannotBeOpened:
            try files.setAttributes([.posixPermissions: 0], ofItemAtPath: lock)
            (problem, fix) = ("jugi cannot lock \(lock), because you cannot open it to read and write.", "Delete \(lock), then run jugi scheduler on again.")
            follow = { try files.removeItem(atPath: lock) }
        case .lockIsANamedPipe:
            try replaceLock { #expect(mkfifo(lock, 0o600) == 0) }
            (problem, fix) = ("jugi cannot lock \(lock), because it is neither a file nor a folder.", "Delete \(lock), then run jugi scheduler on again.")
            follow = { try files.removeItem(atPath: lock) }
        case .lockIsALinkInAFolderThatCannotBeWritten:
            try replaceLock { try files.createSymbolicLink(atPath: lock, withDestinationPath: outsideFile) }
            try files.setAttributes([.posixPermissions: 0o500], ofItemAtPath: scheduler)
            (problem, fix) = (
                "jugi cannot lock \(lock), because it is a symbolic link, which jugi does not follow there.",
                "Make \(scheduler) a folder that you can write to, such as with chmod u+rwx \(scheduler), delete \(lock), then run jugi scheduler on again."
            )
            follow = {
                try files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: scheduler)
                try files.removeItem(atPath: lock)
            }
        case .folderCannotBeWritten:
            try files.removeItem(atPath: lock)
            try files.setAttributes([.posixPermissions: 0o500], ofItemAtPath: scheduler)
            (problem, fix) = (
                "jugi cannot lock \(lock): Permission denied.",
                "Make \(scheduler) a folder that you can write to, such as with chmod u+rwx \(scheduler), then run jugi scheduler on again."
            )
            follow = { try files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: scheduler) }
        case .folderIsALinkToNothing:
            try files.removeItem(atPath: scheduler)
            try files.createSymbolicLink(atPath: scheduler, withDestinationPath: missing)
            (problem, fix) = (
                "jugi cannot lock \(lock), because \(scheduler) is a symbolic link to \(missing), which is not a folder that you can write to.",
                "Delete the link \(scheduler), then run jugi scheduler on again."
            )
            follow = { try files.removeItem(atPath: scheduler) }
        case .folderIsAFile:
            try files.removeItem(atPath: scheduler)
            try write("not a folder", to: URL(fileURLWithPath: scheduler))
            (problem, fix) = ("jugi cannot lock \(lock), because \(scheduler) is not a folder.", "Move \(scheduler) away, then run jugi scheduler on again.")
            follow = { try files.moveItem(atPath: scheduler, toPath: folder.appending(component: "moved away").path) }
        case .lockIsAFolderBehindALinkToAWritableFolder:
            // on, off, and the tick use the folder that the link leads to, so the fix deletes the .lock there.
            let linked = folder.appending(component: "linked scheduler").path
            try files.moveItem(atPath: scheduler, toPath: linked)
            try files.createSymbolicLink(atPath: scheduler, withDestinationPath: linked)
            try replaceLock { try files.createDirectory(atPath: lock, withIntermediateDirectories: false) }
            (problem, fix) = ("jugi cannot lock \(lock), because it is a folder.", "Delete \(lock), then run jugi scheduler on again.")
            follow = { try files.removeItem(atPath: lock) }
        case .folderIsALinkToAFileSystemWithoutLocks:
            // The folder that the link leads to stands for a disk without advisory locks. Moving the home would keep the
            // link, so the fix deletes it, and on creates the folder in the home.
            let linked = folder.appending(component: "linked scheduler").path
            try files.moveItem(atPath: scheduler, toPath: linked)
            try files.createSymbolicLink(atPath: scheduler, withDestinationPath: linked)
            let resolved = try #require(realpath(linked, nil))
            let noLocks = String(cString: resolved) + "/"
            free(resolved)
            control.tryLock = { descriptor in
                var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))
                guard fcntl(descriptor, F_GETPATH, &buffer) == 0 else { return errno }
                let path = buffer.withUnsafeBufferPointer { String(cString: $0.baseAddress!) }
                return path.hasPrefix(noLocks) ? ENOTSUP : flock(descriptor, LOCK_EX | LOCK_NB) == 0 ? 0 : errno
            }
            (problem, fix) = (
                "jugi cannot lock \(lock), because \(scheduler) is a symbolic link to \(linked), which lies on a file system that has no advisory locks.",
                "Delete the link \(scheduler), then run jugi scheduler on again."
            )
            follow = { try files.removeItem(atPath: scheduler) }
        }

        #expect(outcome { try control.turnOn(program: machine.program) } == "\(problem) \(unchanged) \(fix)")
        #expect(machine.launchd.calls.isEmpty)
        #expect(machine.fileProgram == machine.oldProgram)

        try follow()
        #expect(outcome { try control.turnOn(program: machine.program) }.hasPrefix("ticked"))
        #expect(machine.launchd.loaded[machine.label]?.program == machine.program)
        #expect(snapshot(outside) == before, "nothing outside the home changed")
        #expect(!files.fileExists(atPath: missing))
    }
}

/// Every run takes its job lock in the same home, so `on` refuses where the file system has no advisory locks. File
/// systems say so with any of three codes.
@Test(arguments: [ENOTSUP, EOPNOTSUPP, ENOLCK])
func schedulerOnOnAFileSystemWithoutAdvisoryLocksSaysSoAndLeavesTheEntryAsItWas(code: Int32) throws {
    try withTemporaryFolder { folder in
        let machine = try SchedulerMachine(folder)
        var control = machine.control
        control.tryLock = { _ in code }
        let lock = machine.store.home.appending(path: "scheduler/.lock").path

        #expect(throws: SchedulerError.cannotLock(path: lock, problem: .noLocks(home: machine.store.home.path, problem: String(cString: strerror(code))))) {
            try control.turnOn(program: machine.program)
        }
        #expect(machine.launchd.calls.isEmpty, "in a new home too, the entry was left as it was")
        #expect(!machine.fileExists)
        #expect("\(SchedulerError.cannotLock(path: lock, problem: .noLocks(home: "/srv/jugi-test", problem: "Operation not supported")))".hasSuffix(
            "The file system that holds /srv/jugi-test has no advisory locks. jugi scheduler on and off of one home take turns through this lock, and each run locks its job in the same home, so this command left the launchd entry as it was. Run jugi scheduler off, move the home to a disk that has them, such as the startup disk, set JUGI_HOME to its new path, then run jugi scheduler on again."
        ))
    }
}

/// Turning off must work in a home where `on` cannot take the lock.
@Test(arguments: [false, true])
func schedulerOffGoesOnWithoutALockThatItCannotTake(fileSystemHasNoLocks: Bool) throws {
    try withTemporaryFolder { folder in
        let machine = try SchedulerMachine(folder)
        _ = try machine.control.turnOn(program: machine.oldProgram)
        var control = machine.control
        if fileSystemHasNoLocks {
            control.tryLock = { _ in ENOTSUP }
        } else {
            let lock = machine.store.home.appending(path: "scheduler/.lock")
            try FileManager.default.removeItem(at: lock)
            try FileManager.default.createDirectory(at: lock, withIntermediateDirectories: false)
        }

        #expect(try control.turnOff())
        #expect(machine.launchd.loaded.isEmpty)
        #expect(!machine.fileExists)
    }
}

@Test(arguments: ["on", "off"])
func aCallThatWaitsForTheLockLongerThanItsWaitChangesNothing(command: String) throws {
    try withTemporaryFolder { folder in
        let machine = try SchedulerMachine(folder)
        _ = try machine.control.turnOn(program: machine.oldProgram)
        machine.launchd.calls = []
        let lock = machine.store.home.appending(path: "scheduler/.lock").path
        let held = open(lock, O_RDWR)
        defer { close(held) }
        #expect(flock(held, LOCK_EX) == 0)
        let start = machine.clock.uptime

        #expect(throws: SchedulerError.lockHeld(path: lock, seconds: 40)) {
            if command == "on" { _ = try machine.control.turnOn(program: machine.program) } else { _ = try machine.control.turnOff() }
        }
        #expect(start.duration(to: machine.clock.uptime) >= .seconds(40))
        #expect(machine.launchd.calls.isEmpty)
        #expect(machine.fileProgram == machine.oldProgram)
    }
}

/// Both waits run on time that setting the clock does not move, so a clock set back by 30 seconds just after a wait
/// starts makes it no longer.
@Test(arguments: ["the lock", "the tick"])
func aClockSetBackDoesNotMakeAWaitLonger(wait: String) throws {
    try withTemporaryFolder { folder in
        let machine = try SchedulerMachine(folder, ticksWhenLoaded: false)
        let lock = machine.store.home.appending(path: "scheduler/.lock").path
        try FileManager.default.createDirectory(atPath: machine.store.home.appending(component: "scheduler").path, withIntermediateDirectories: true)
        let held = open(lock, O_RDWR | O_CREAT, 0o600)
        defer { close(held) }
        if wait == "the lock" { #expect(flock(held, LOCK_EX) == 0) }
        var control = machine.control
        let (sleep, clock) = (control.sleep, machine.clock)
        var slept: TimeInterval = 0
        control.sleep = { seconds in
            sleep(seconds)
            if slept == 0 { clock.now -= 30 }
            slept += seconds
        }

        let ended = outcome { try control.turnOn(program: machine.program) }

        #expect(ended == (wait == "the lock" ? "\(SchedulerError.lockHeld(path: lock, seconds: 40))" : "noTick"))
        #expect(slept < (wait == "the lock" ? 41 : 11), "waited \(slept) seconds")
    }
}

/// A call that finds the lock held says once that it waits for another call of the home. One that finds it free says
/// nothing.
@Test(arguments: [false, true])
func aCallThatWaitsForTheLockSaysSoOnce(held: Bool) throws {
    try withTemporaryFolder { folder in
        let machine = try SchedulerMachine(folder)
        _ = try machine.control.turnOn(program: machine.oldProgram)
        let lock = machine.store.home.appending(path: "scheduler/.lock").path
        let holder = open(lock, O_RDWR)
        defer { close(holder) }
        if held { #expect(flock(holder, LOCK_EX) == 0) }
        var control = machine.control
        var said: [String] = []
        control.onWait = { said.append($0) }

        _ = outcome { try control.turnOff() }

        #expect(said == (held ? ["Waiting up to 40 seconds for another jugi scheduler on or off of this home to end."] : []))
    }
}

@Test func noLaunchctlFailurePassesOnTheAdviceToRunAsRoot() {
    let failure = LaunchctlError(arguments: ["bootstrap", "gui/501", "/srv/entry.plist"], status: 5, output: FakeLaunchd.alreadyLoaded)
    #expect(failure.description == "launchctl bootstrap gui/501 /srv/entry.plist failed with exit code 5: Bootstrap failed: 5: Input/output error")
}

@Test func howTheLastTickEndedIsReadFromThePrintoutOfLaunchd() {
    let printed = "gui/501/io.github.dc7303.jugi.tick = {\n\tstate = not running\n\truns = 3\n\tlast exit code = 1\n\n\tevent triggers = {\n\t}\n}\n"
    #expect(lastEnd(printed: printed) == .exited(1))
    #expect(lastEnd(printed: printed.replacingOccurrences(of: "= 1", with: "= 78: EX_CONFIG")) == .exited(78))
    #expect(lastEnd(printed: printed.replacingOccurrences(of: "= 1", with: "= (never exited)")) == nil)
    let signal = printed.replacingOccurrences(of: "last exit code = 1", with: "last terminating signal = Abort trap: 6")
    #expect(lastEnd(printed: signal) == .signal(6, name: "Abort trap"))
    #expect(lastEnd(printed: signal.replacingOccurrences(of: "Abort trap: 6", with: "Killed: 9")) == .signal(9, name: "Killed"))
    #expect(lastEnd(printed: "") == nil)
}
