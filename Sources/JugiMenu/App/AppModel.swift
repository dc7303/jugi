import AppKit
import JugiCore
import JugiMenuCore
import Observation

struct AppSetup: Sendable {
    let store: Store
    let userHome: URL
    let starter: RunStarter
    let terminals: TerminalLookup
    /// The `launchctl print` calls that run now, which the app stops when it quits.
    let launchctlCalls = RunningChildren()

    static func current() -> AppSetup {
        let files = FileManager.default
        let userHome = files.homeDirectoryForCurrentUser
        let home = Store.home(
            environment: ProcessInfo.processInfo.environment,
            userHome: userHome,
            currentDirectory: URL(filePath: files.currentDirectoryPath, directoryHint: .isDirectory)
        )
        let executable = Bundle.main.executableURL ?? URL(filePath: CommandLine.arguments[0])
        let jugi = executable.resolvingSymlinksInPath().deletingLastPathComponent().appending(component: "jugi")
        let terminals = TerminalLookup(choice: TerminalChoice(userHome: userHome)) { type in
            NSWorkspace.shared.urlForApplication(toOpen: type).flatMap { Bundle(url: $0)?.bundleIdentifier }
        } apps: { type in
            NSWorkspace.shared.urlsForApplications(toOpen: type)
        }
        return AppSetup(store: Store(home: home), userHome: userHome, starter: RunStarter(jugi: jugi), terminals: terminals)
    }

    var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .autoupdatingCurrent
        return calendar
    }

    var entryFile: URL { LaunchdEntry.file(home: store.home, userHome: userHome) }

    var files: MenuFiles { MenuFiles(userHome: userHome) }

    /// What launchd says about this home's entry, as `jugi scheduler status` asks it. It waits for launchctl, which
    /// answers within milliseconds, and is stopped after 10 seconds.
    func askLaunchd() -> LaunchdAnswer {
        store.askLaunchd(userHome: userHome, launchctl: SystemLaunchctl(children: launchctlCalls))
    }

    /// How the person arranged the panel, as `arrangement.json` in the jugi home has it.
    func readArrangement() -> Arrangement.Kept {
        store.readArrangement()
    }

    /// The panel as the files have it now. `kept` is the arrangement that the app holds, or nil to read `arrangement.json`.
    func snapshot(now: Date = Date(), launchd: LaunchdAnswer?, kept: Arrangement.Kept? = nil) -> Snapshot {
        makeSnapshot(
            store.menuState(userHome: userHome, now: now, calendar: calendar, launchd: launchd, terminals: terminals),
            now: now, calendar: calendar, kept: kept ?? readArrangement()
        )
    }
}

/// What the panel asks about before it deletes it, under its row or its heading.
enum Deletion: Equatable {
    case job(JobID)
    case heading(HeadingID)

    /// Whether `snapshot` still gives the question: the job's row offers Delete, or the heading holds a job that shows.
    func asks(in snapshot: Snapshot) -> Bool {
        switch self {
        case .job(let id): snapshot.rows.contains { $0.id == id && $0.actions.contains(.delete) }
        case .heading(let id): snapshot.deleteQuestion(for: id) != nil
        }
    }
}

@MainActor
@Observable
final class AppModel {
    let setup: AppSetup
    private(set) var snapshot: Snapshot
    var banner: Banner?
    private(set) var starting: Set<JobID> = []
    /// The jobs whose run the person asked to stop, while the run goes.
    var stopping: Set<JobID> = []
    /// The job or the heading whose delete the panel asks about.
    var confirmingDelete: Deletion?
    /// The heading whose name the person types in place.
    var renaming: HeadingID?
    /// The change that `jugi scheduler` is making while it runs.
    var schedulerChange: RunStarter.SchedulerChange?
    private(set) var notificationsOn: Bool
    /// What macOS allows, and whether it opens the app at login: nil until the app has asked macOS, and always in an app
    /// without a notification center or a login item, such as `swift run JugiMenu`.
    var notificationPermission: NotificationPermission?
    var loginStatus: LoginItemStatus?

    @ObservationIgnored private var notifier: (any Notifier)?
    @ObservationIgnored private var loginItem: (any LoginItem)?
    @ObservationIgnored private var teller: Teller?
    /// The notifications that are being posted, which the next ones wait for, so that macOS asks the person once.
    @ObservationIgnored private var posting: Task<Void, Never>?
    @ObservationIgnored private var watcher: FileWatcher?
    @ObservationIgnored private var clockReload: Timer?
    @ObservationIgnored private let form = FormWindow()
    @ObservationIgnored private let settings = SettingsWindow()
    @ObservationIgnored private var state: MenuState?
    @ObservationIgnored private var settledReload: Timer?
    @ObservationIgnored private var keepingSince: Date?
    /// launchd's last answer about this home's entry, which the scheduler's health needs.
    @ObservationIgnored private var launchd: LaunchdAnswer?
    @ObservationIgnored private var askingLaunchd = false
    @ObservationIgnored private var askLaunchdAgain = false
    /// The app's own `jugi scheduler` command has ended, and its progress shows until launchd answers about the files it left.
    @ObservationIgnored private var changeEnded = false
    /// What the person chose for the rows' boxes of what went wrong.
    @ObservationIgnored private var boxes: [JobID: BoxChoice] = [:]
    /// What the app's own file gave when the app started, and after each change the arrangement that the app wrote there.
    @ObservationIgnored private var kept: Arrangement.Kept

    private static let clockReloadSeconds: TimeInterval = 30
    private static let longestKeep: TimeInterval = 2

    init(setup: AppSetup, launchd: LaunchdAnswer? = nil) {
        self.setup = setup
        self.launchd = launchd
        let kept = setup.readArrangement()
        self.kept = kept
        snapshot = setup.snapshot(launchd: launchd, kept: kept)
        notificationsOn = setup.files.notificationsAreOn()
    }

    /// Starts watching the files. The app tells the person what needs them through `notifier`, and opens at login
    /// through `loginItem`, which are nil outside `Jugi.app`, because macOS gives a bare executable neither.
    func start(notifier: (any Notifier)?, loginItem: (any LoginItem)?) {
        self.notifier = notifier
        self.loginItem = loginItem
        if notifier != nil { teller = Teller(files: setup.files, home: setup.store.home) }
        readSwitches()
        do {
            try FileManager.default.createDirectory(
                at: setup.store.home, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]
            )
        } catch {
            banner = Banner("jugi could not create its folder \(setup.store.home.path): \(error.localizedDescription)")
        }
        let entry = setup.entryFile
        watcher = FileWatcher(
            folders: [setup.store.home, entry.deletingLastPathComponent()],
            names: ["job.json", "prompt.md", "run.json", ".lock", "heartbeat", entry.lastPathComponent]
        ) { [weak self] in self?.reload() }
        if watcher == nil {
            banner = Banner("jugi cannot watch its folder, so the menu updates only every \(Int(Self.clockReloadSeconds)) seconds.")
        }
        let clockReload = Timer(timeInterval: Self.clockReloadSeconds, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        clockReload.tolerance = 5
        RunLoop.main.add(clockReload, forMode: .common)
        self.clockReload = clockReload
        snapshot = setup.snapshot(launchd: launchd, kept: kept)
        askLaunchd()
    }

    /// Reads the files again and asks launchd again, which tells how the last tick ended, and which no file shows.
    func refresh() {
        reload()
        askLaunchd()
    }

    /// Asks launchd off the main thread, because launchctl may take up to its limit to answer, one call at a time, and
    /// reloads when the answer changes or the files changed since the last one.
    private func askLaunchd() {
        guard !askingLaunchd else {
            askLaunchdAgain = true
            return
        }
        askingLaunchd = true
        let setup = setup
        Task.detached {
            let answer = setup.askLaunchd()
            await MainActor.run {
                self.askingLaunchd = false
                let again = self.askLaunchdAgain
                self.askLaunchdAgain = false
                if answer != self.launchd || self.state?.answerIsOld == true {
                    self.launchd = answer
                    self.reload()
                }
                // An ask that reload started began after the request, so it answers it.
                if again, !self.askingLaunchd { self.askLaunchd() }
            }
        }
    }

    func reload() {
        let now = Date()
        let before = now.timeIntervalSince(keepingSince ?? now) < Self.longestKeep ? state : nil
        let state = setup.store.menuState(
            userHome: setup.userHome, now: now, calendar: setup.calendar, launchd: launchd, terminals: setup.terminals,
            shown: self.state?.scheduler, before: before
        )
        self.state = state
        if state.answerIsOld { askLaunchd() }
        if changeEnded, !state.answerIsOld {
            changeEnded = false
            schedulerChange = nil
        }
        keepingSince = state.settles == nil ? nil : keepingSince ?? now
        settledReload?.invalidate()
        settledReload = state.settles.map { settles in
            let timer = Timer(fire: settles.addingTimeInterval(0.02), interval: 0, repeats: false) { [weak self] _ in
                MainActor.assumeIsolated { self?.reload() }
            }
            RunLoop.main.add(timer, forMode: .common)
            return timer
        }
        let next = makeSnapshot(state, now: now, calendar: setup.calendar, boxes: boxes, stopping: stopping, kept: kept)
        boxes = next.keeping(boxes)
        starting = starting.filter { id in next.rows.contains { $0.id == id && $0.mark != .running } }
        stopping = stopping.filter { id in next.rows.contains { $0.id == id && $0.mark == .running } }
        if let deletion = confirmingDelete, !deletion.asks(in: next) { confirmingDelete = nil }
        if let id = renaming, !next.groups.contains(where: { $0.id == id }) { renaming = nil }
        tell(next, schedulerKnown: state.scheduler != nil)
        guard next != snapshot else { return }
        snapshot = next
    }

    func perform(_ action: RowAction, on row: Row) {
        switch action {
        case .runNow:
            runNow(row.id)
        case .stopRun:
            stopRun(row.id)
        case .pause:
            change(.pause(row.id)) { _ = try setup.store.pauseJob(row.id, now: Date()) }
        case .resume:
            change(.resume(row.id)) { _ = try setup.store.resumeJob(row.id, now: Date()) }
        case .edit:
            edit(row.id)
        case .openConversation:
            if let run = row.newestRunWithSession { openConversation(row.id, run) }
        case .copyCommand:
            copyCommand(of: row, to: .general)
        case .showRunFolder:
            if let run = row.newestRunNotSkipped {
                NSWorkspace.shared.activateFileViewerSelecting([setup.store.runFolder(run, of: row.id)])
            }
        case .delete:
            confirmingDelete = .job(row.id)
        case .showWhatWentWrong:
            boxes[row.id] = .shown
            reload()
        case .hideWhatWentWrong:
            boxes[row.id] = row.lastRun.map { .hidden($0.text.run) }
            reload()
        }
    }

    func runNow(_ id: JobID) {
        guard !starting.contains(id) else { return }
        let name = snapshot.rows.first { $0.id == id }?.name ?? id.rawValue
        do {
            try setup.starter.run(id) { ending in
                Task { @MainActor [weak self] in self?.runEnded(id, name: name, ending: ending) }
            }
            starting.insert(id)
        } catch {
            banner = Banner(error.description, about: .run(id))
        }
    }

    private func runEnded(_ id: JobID, name: String, ending: Result<ExitStatus, StartError>) {
        starting.remove(id)
        if let notice = RunStarter.notice(name: name, id: id, ending: ending) {
            banner = Banner(notice, about: .run(id))
        } else {
            succeeded(.run(id))
        }
        reload()
    }

    /// Stops the job's run off the main thread, because the stop waits until the run has ended.
    func stopRun(_ id: JobID) {
        guard !stopping.contains(id) else { return }
        let name = snapshot.rows.first { $0.id == id }?.name ?? id.rawValue
        stopping.insert(id)
        reload()
        let store = setup.store
        Task.detached {
            var failure: Banner?
            do {
                _ = try store.stopRun(of: id)
            } catch {
                failure = .stopFailed(error, name: name, id: id)
            }
            await MainActor.run { [failure] in
                self.stopping.remove(id)
                if let failure {
                    self.banner = failure
                } else {
                    self.succeeded(.stop(id))
                }
                self.reload()
            }
        }
    }

    func delete(_ id: JobID) {
        confirmingDelete = nil
        let name = snapshot.rows.first { $0.id == id }?.name ?? id.rawValue
        do {
            try setup.store.removeJob(id)
            succeeded(.delete(id))
        } catch {
            banner = .deleteFailed(error, name: name, id: id)
        }
        reload()
    }

    func turnScheduler(_ change: RunStarter.SchedulerChange) {
        guard schedulerChange == nil else { return }
        schedulerChange = change
        let starter = setup.starter
        Task.detached {
            var failure: String?
            do throws(StartError) {
                try starter.scheduler(change)
            } catch {
                failure = error.description
            }
            await MainActor.run { [failure] in
                if let failure {
                    self.banner = Banner(failure, about: .scheduler(change))
                } else {
                    self.succeeded(.scheduler(change))
                }
                self.changeEnded = true
                self.refresh()
            }
        }
    }

    func openJugiFolder() {
        NSWorkspace.shared.open(setup.store.home)
    }

    /// Changes how the panel is arranged, and keeps the result in `arrangement.json`. The change starts from every job
    /// where the panel shows it, so the first one keeps the order that the person sees. A change that changes nothing
    /// writes nothing.
    func arrange(_ change: Arrangement.Change) {
        let next = snapshot.arrangement.applying(change)
        guard next != snapshot.arrangement else { return }
        do {
            try setup.store.saveArrangement(next)
            kept = Arrangement.Kept(next)
            succeeded(.arrange)
        } catch {
            // The error names the file and the problem.
            banner = Banner("jugi could not keep how you arranged the panel in \(error)", about: .arrange)
        }
        reload()
    }

    /// Deletes the heading at once when no job that the panel shows is under it, and otherwise asks first, under the
    /// heading. `asked` is for the answer to that question.
    func deleteHeading(_ id: HeadingID, asked: Bool = false) {
        if !asked, snapshot.deleteQuestion(for: id) != nil {
            confirmingDelete = .heading(id)
            return
        }
        if confirmingDelete == .heading(id) { confirmingDelete = nil }
        arrange(.deleteHeading(id))
    }

    /// Adds a heading at the end of the list, and lets the person type its name at once.
    func addHeading() {
        let id = HeadingID.random()
        arrange(.addHeading(id, name: "New Heading"))
        if snapshot.groups.contains(where: { $0.id == id }) { renaming = id }
    }

    /// Ends the typing of a heading's name, with the name to keep, or with nil to keep the old one.
    func endRenaming(_ id: HeadingID, name: String?) {
        if renaming == id { renaming = nil }
        if let name { arrange(.renameHeading(id, to: name)) }
    }

    /// Posts what the person has not been told yet: a run that blocked a job, a run that failed or timed out, and
    /// automatic runs that stopped working.
    private func tell(_ next: Snapshot, schedulerKnown: Bool) {
        guard let notifier, var teller else { return }
        let news = teller.news(in: next, schedulerKnown: schedulerKnown, awake: .now, switchOn: notificationsOn)
        self.teller = teller
        // No action clears it: a notification posted in the same reload must not take it away.
        if let problem = news.problem { banner = Banner(problem) }
        guard !news.alerts.isEmpty else { return }
        let before = posting
        posting = Task {
            await before?.value
            if let problem = await notifier.deliver(news.alerts) {
                banner = Banner(problem, about: .notifications)
            } else {
                succeeded(.notifications)
            }
            show(await notifier.permission())
        }
    }

    /// Asks macOS what the switches of the Settings window show: whether it allows notifications, and whether it opens the
    /// app at login. The person may have changed either in System Settings since the window last came to the front.
    func readSwitches() {
        readLoginStatus()
        guard let notifier else { return }
        Task { show(await notifier.permission()) }
    }

    private func readLoginStatus() {
        if let status = loginItem?.status, status != loginStatus { loginStatus = status }
    }

    private func show(_ permission: NotificationPermission) {
        if permission != notificationPermission { notificationPermission = permission }
    }

    func turnNotifications(_ on: Bool) {
        do throws(StartError) {
            try setup.files.turnNotifications(on)
            notificationsOn = on
            succeeded(.notifications)
        } catch {
            banner = Banner(error.description, about: .notifications)
        }
    }

    func turnOpenAtLogin(_ on: Bool) {
        guard let loginItem else { return }
        do throws(StartError) {
            try loginItem.turn(on)
            succeeded(.openAtLogin)
        } catch {
            banner = Banner(error.description, about: .openAtLogin)
        }
        readLoginStatus()
    }

    /// Opens the form of a new job, with `heading` chosen, or no heading.
    func newJob(under heading: HeadingID? = nil) {
        form.show(JobForm(headings: snapshot.arrangement.headings, under: heading), model: self)
    }

    func openSettings() {
        settings.show(model: self)
    }

    func edit(_ id: JobID) {
        do {
            form.show(JobForm(job: try setup.store.loadJob(id), prompt: try setup.store.loadPrompt(id)), model: self)
            succeeded(.edit(id))
        } catch {
            banner = Banner("\(error)", about: .edit(id))
            reload()
        }
    }

    func save(_ form: JobForm) throws(FormError) {
        defer { reload() }
        _ = try form.save(to: setup.store, now: Date(), calendar: setup.calendar)
    }

    /// Puts the command that opens the row's last conversation on `pasteboard`, which is the clipboard for the row's action.
    func copyCommand(of row: Row, to pasteboard: NSPasteboard) {
        guard let run = row.newestRunWithSession else { return }
        pasteboard.clearContents()
        pasteboard.setString(setup.starter.conversationCommand(home: setup.store.home, userHome: setup.userHome, job: row.id, run: run), forType: .string)
    }

    /// Keeps the app chosen to open conversations, or with nil forgets the choice, so that the default opens them.
    func chooseTerminal(_ app: TerminalApp?) {
        do throws(StartError) {
            try setup.terminals.choice.save(app)
            succeeded(.chooseTerminal)
        } catch {
            banner = Banner(error.description, about: .chooseTerminal)
        }
        reload()
    }

    /// Asks macOS to open the script with the app, as Finder's Open With does, which needs no automation permission. The
    /// panel reads the files again, so that it names the app that opens the conversation.
    private func openConversation(_ job: JobID, _ run: RunID) {
        let starter = setup.starter, home = setup.store.home, terminals = setup.terminals
        Task {
            do throws(StartError) {
                try await starter.openConversation(home: home, job: job, run: run, in: FileManager.default.temporaryDirectory, terminals: terminals) {
                    _ = try await NSWorkspace.shared.open([$0], withApplicationAt: $1, configuration: NSWorkspace.OpenConfiguration())
                }
                succeeded(.openConversation(job))
            } catch {
                banner = Banner(error.description, about: .openConversation(job))
            }
        }
        reload()
    }

    private func change(_ action: Banner.Action, _ body: () throws -> Void) {
        do {
            try body()
            succeeded(action)
        } catch {
            banner = Banner("\(error)", about: action)
        }
        reload()
    }

    private func succeeded(_ action: Banner.Action) {
        banner = banner?.after(action)
    }
}
