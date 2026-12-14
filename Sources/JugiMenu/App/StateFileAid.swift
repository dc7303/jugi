import AppKit
import JugiCore
import JugiMenuCore
import Observation

@MainActor
final class StateFileAid {
    private let url: URL
    private let model: AppModel
    private let notifier: RecordingNotifier
    private let loginItem: RecordingLoginItem
    /// What a click on a notification would do, as the last `click` found.
    private var click: NotificationClick?
    /// What the last `copy` put on a pasteboard of its own, which a test reads here instead of from the clipboard.
    private var copied: String?

    init(url: URL, model: AppModel, notifier: RecordingNotifier, loginItem: RecordingLoginItem) {
        self.url = url
        self.model = model
        self.notifier = notifier
        self.loginItem = loginItem
        writeOnEachChange()
        let lines = AsyncStream<String> { continuation in
            Thread.detachNewThread {
                while let line = readLine() { continuation.yield(line) }
                continuation.finish()
            }
        }
        Task {
            for await line in lines { command(line) }
        }
    }

    private func writeOnEachChange() {
        withObservationTracking { write() } onChange: {
            Task { @MainActor in self.writeOnEachChange() }
        }
    }

    /// The snapshot, then the banner, what the panel says while a jugi scheduler command runs, what `copy` copied, the
    /// switches of the Settings window, and what the app would have posted and asked macOS.
    private func write() {
        guard case .object(let keys) = model.snapshot.json else { return }
        let alerts = notifier.posted.map { JSONValue.object([("id", .string($0.id)), ("title", .string($0.title)), ("body", .string($0.body))]) }
        let state = JSONValue.object(
            keys + [("banner", .optional(model.banner?.text)), ("progress", .optional(model.schedulerChange?.progress)), ("copied", .optional(copied))]
                + switchesJSON(notificationsOn: model.notificationsOn, permission: model.notificationPermission, login: model.loginStatus)
                + [
                    ("posted", .array(alerts)), ("permissionAsks", .int(notifier.asks)),
                    ("loginCalls", .array(loginItem.calls.map(JSONValue.string))), ("click", .optional(click?.rawValue)),
                ]
        )
        do {
            try Data((state.serialized(expandedLevels: 1) + "\n").utf8).write(to: url, options: .atomic)
        } catch {
            FileHandle.standardError.write(Data("JugiMenu: could not write \(url.path): \(error.localizedDescription)\n".utf8))
        }
    }

    private func command(_ line: String) {
        let words = line.split(separator: " ").map(String.init)
        let row = { (action: RowAction) in
            words.count == 2 ? self.model.snapshot.rows.first { $0.id.rawValue == words[1] && $0.actions.contains(action) } : nil
        }
        let on = words.count == 2 && ["on", "off"].contains(words[1]) ? words[1] == "on" : nil
        if words.count == 2, words[0] == "run", let id = try? JobID(words[1]) {
            model.runNow(id)
        } else if words.first == "open", let row = row(.openConversation) {
            model.perform(.openConversation, on: row)
        } else if words.first == "copy", let row = row(.copyCommand) {
            let pasteboard = NSPasteboard.withUniqueName()
            defer { pasteboard.releaseGlobally() }
            model.copyCommand(of: row, to: pasteboard)
            copied = pasteboard.string(forType: .string)
            write()
        } else if words == ["terminal", "macos"] {
            model.chooseTerminal(nil)
        } else if words.count == 2, words[0] == "terminal", let app = model.snapshot.terminals.offered.first(where: { $0.id == words[1] }) {
            model.chooseTerminal(app)
        } else if words.count == 2, words[0] == "scheduler", let change = RunStarter.SchedulerChange(rawValue: words[1]) {
            model.turnScheduler(change)
        } else if words.first == "notifications", let on {
            model.turnNotifications(on)
        } else if words.first == "login", let on {
            model.turnOpenAtLogin(on)
        } else if words == ["click"] {
            click = NotificationClick.now()
            write()
        } else {
            FileHandle.standardError.write(Data("""
                JugiMenu: unknown command '\(line)'. Send run <job-id>, open <job-id> or copy <job-id> for a job with a conversation, \
                terminal <bundle-id> of an offered app, terminal macos, scheduler on, scheduler off, notifications on, \
                notifications off, login on, login off, or click.

                """.utf8))
        }
    }
}

/// The switches of the Settings window, as `--dump-state` and the state file give them, with `null` for what the app did
/// not ask macOS.
func switchesJSON(notificationsOn: Bool, permission: NotificationPermission?, login: LoginItemStatus?) -> [(key: String, value: JSONValue)] {
    [("notifications", .bool(notificationsOn)), ("notificationPermission", .optional(permission?.rawValue)), ("openAtLogin", .optional(login?.rawValue))]
}

/// Stands in for macOS's notification center while the aid runs the app: it records what the app would post, and
/// answers the first question as a person who allows notifications.
@MainActor
@Observable
final class RecordingNotifier: Notifier {
    private(set) var posted: [Alert] = []
    private(set) var asks = 0
    private var answer = NotificationPermission.notAsked

    func permission() -> NotificationPermission {
        answer
    }

    func ask() -> Bool {
        asks += 1
        answer = .allowed
        return true
    }

    func post(_ alert: Alert) {
        posted.append(alert)
    }
}

/// Stands in for macOS's login items while the aid runs the app: it records each call, and its status follows them.
@Observable
final class RecordingLoginItem: LoginItem {
    private(set) var status = LoginItemStatus.notRegistered
    private(set) var calls: [String] = []

    func register() {
        calls.append("register")
        status = .enabled
    }

    func unregister() {
        calls.append("unregister")
        status = .notRegistered
    }
}
