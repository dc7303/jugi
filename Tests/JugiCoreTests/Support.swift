import Foundation
import JugiCore

func utc(_ text: String) -> Date {
    try! Date.ISO8601FormatStyle().parse(text)
}

func calendar(_ timeZone: String) -> Calendar {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: timeZone)!
    return calendar
}

let utcCalendar = calendar("UTC")

/// Runs `body` with a fresh folder and deletes the folder afterwards.
func withTemporaryFolder(_ body: (URL) throws -> Void) throws {
    let folder = FileManager.default.temporaryDirectory.appending(component: "jugi-tests-\(UUID().uuidString)", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    try body(folder)
}

/// `url` with every symbolic link in it followed, such as /private/var for /var, as jugi names the folder that a link
/// leads to.
func physical(_ url: URL) -> URL {
    guard let resolved = realpath(url.path, nil) else { return url }
    defer { free(resolved) }
    return URL(fileURLWithPath: String(cString: resolved), isDirectory: true)
}

func write(_ text: String, to file: URL) throws {
    try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data(text.utf8).write(to: file)
}

/// Another process that takes or tests the same kind of lock a run takes: an fcntl write lock on the whole file.
final class OtherProcess {
    private let process = Process()
    private let input = Pipe()
    private let output = Pipe()

    /// Takes the lock and holds it until `stop()` or `kill()`.
    static func holdingLock(on url: URL) throws -> OtherProcess {
        let holder = try OtherProcess(script: """
            import fcntl, sys
            f = open(sys.argv[1], "a")
            fcntl.lockf(f, fcntl.LOCK_EX | fcntl.LOCK_NB)
            print("locked", flush=True)
            sys.stdin.read()
            """, url.path)
        guard holder.readLine() == "locked" else { throw Failure("the other process could not take the lock") }
        return holder
    }

    /// Waits for the first change in a job's runs folder, then starts a run there the way a runner does:
    /// it claims a run folder, then tries the job lock. `readLine()` then returns "locked" or "busy".
    static func startingARunWhenFolderChanges(_ runs: URL, claiming runID: String) throws -> OtherProcess {
        let starter = try OtherProcess(script: """
            import fcntl, os, select, sys
            runs, claim = sys.argv[1], sys.argv[2]
            queue = select.kqueue()
            folder = os.open(runs, os.O_RDONLY)
            queue.control([select.kevent(folder, filter=select.KQ_FILTER_VNODE, flags=select.KQ_EV_ADD | select.KQ_EV_CLEAR, fflags=select.KQ_NOTE_WRITE)], 0)
            print("watching", flush=True)
            queue.control(None, 1)
            os.mkdir(os.path.join(runs, claim), 0o700)
            lock = open(os.path.join(runs, ".lock"), "a")
            try:
                fcntl.lockf(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
                print("locked", flush=True)
            except OSError:
                print("busy", flush=True)
            """, runs.path, runID)
        guard starter.readLine() == "watching" else { throw Failure("the other process could not watch \(runs.path)") }
        return starter
    }

    /// Takes and frees the lock over and over for `seconds`. `readLine()` then returns the number of tries and
    /// the number that found the lock taken.
    static func takingAndFreeingLock(on url: URL, for seconds: Double) throws -> OtherProcess {
        let taker = try OtherProcess(script: """
            import fcntl, sys, time
            path, end = sys.argv[1], time.monotonic() + float(sys.argv[2])
            print("started", flush=True)
            tries = taken = 0
            while time.monotonic() < end:
                with open(path, "a") as f:
                    try:
                        fcntl.lockf(f, fcntl.LOCK_EX | fcntl.LOCK_NB)
                    except OSError:
                        taken += 1
                tries += 1
            print(tries, taken, flush=True)
            """, url.path, String(seconds))
        guard taker.readLine() == "started" else { throw Failure("the other process did not start") }
        return taker
    }

    /// Asks from a separate process whether someone holds the lock.
    static func seesLockHeld(on url: URL) throws -> Bool {
        let probe = try OtherProcess(script: """
            import fcntl, sys
            f = open(sys.argv[1], "a")
            try:
                fcntl.lockf(f, fcntl.LOCK_EX | fcntl.LOCK_NB)
                print("free", flush=True)
            except OSError:
                print("held", flush=True)
            """, url.path)
        defer { probe.stop() }
        switch probe.readLine() {
        case "held": return true
        case "free": return false
        case let other: throw Failure("unexpected probe output: \(other)")
        }
    }

    private init(script: String, _ arguments: String...) throws {
        process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        process.arguments = ["-c", script] + arguments
        process.standardInput = input
        process.standardOutput = output
        try process.run()
    }

    var isRunning: Bool { process.isRunning }

    var pid: Int32 { process.processIdentifier }

    func stop() {
        try? input.fileHandleForWriting.close()
        process.waitUntilExit()
    }

    /// Ends the process the way a crash would, with no chance to clean up.
    func kill() {
        Darwin.kill(process.processIdentifier, SIGKILL)
        process.waitUntilExit()
    }

    func readLine() -> String {
        var data = Data()
        while !data.contains(UInt8(ascii: "\n")) {
            let chunk = output.fileHandleForReading.availableData
            if chunk.isEmpty { break }
            data.append(chunk)
        }
        return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

struct Failure: Error, CustomStringConvertible {
    let description: String

    init(_ description: String) {
        self.description = description
    }
}
