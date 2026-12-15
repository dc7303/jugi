import AppKit
import JugiMenuCore
import SwiftUI
import UserNotifications

struct JugiMenuApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        MenuBarExtra {
            PanelView(model: delegate.model)
        } label: {
            MenuBarIcon(model: delegate.model)
        }
        .menuBarExtraStyle(.window)
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let model = AppModel(setup: .current())
    private var stateFileAid: StateFileAid?
    private var terminationSignal: DispatchSourceSignal?
    private let clicks = NotificationClicks()
    /// The aid records what the app would post and register instead, so that a check never shows a person a
    /// notification or changes their login items.
    private var usesSystem: Bool { Mode.current.stateFile == nil && Bundle.main.bundleIdentifier != nil }

    func applicationWillFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        // Without a handler, SIGTERM ends the app at once and leaves a jugi scheduler command or launchctl running.
        signal(SIGTERM, SIG_IGN)
        let terminationSignal = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        terminationSignal.setEventHandler { NSApp.terminate(nil) }
        terminationSignal.resume()
        self.terminationSignal = terminationSignal
        // Before launching ends, so that the click on a notification that started the app reaches it.
        if usesSystem { UNUserNotificationCenter.current().delegate = clicks }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        if let url = Mode.current.stateFile {
            let notifier = RecordingNotifier(), loginItem = RecordingLoginItem()
            model.start(notifier: notifier, loginItem: loginItem)
            stateFileAid = StateFileAid(url: url, model: model, notifier: notifier, loginItem: loginItem)
        } else if usesSystem {
            model.start(notifier: SystemNotifier(), loginItem: SystemLoginItem())
        } else {
            model.start(notifier: nil, loginItem: nil)
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        model.setup.starter.stopSchedulerCommands()
        model.setup.launchctlCalls.stopAll()
    }
}

struct MenuBarIcon: View {
    let model: AppModel

    var body: some View {
        let look = model.snapshot.look
        Image(nsImage: look.image).accessibilityLabel(look.accessibilityLabel)
    }
}

extension Image {
    init(_ symbol: Symbol) {
        self.init(systemName: symbol.rawValue)
    }
}

extension IconLook {
    var accessibilityLabel: String {
        switch self {
        case .normal: "jugi"
        case .running: "jugi: a job is running"
        case .attention: "jugi: something needs attention"
        }
    }
}

extension Mark {
    var color: Color {
        switch self {
        case .attention: .orange
        case .running: .accentColor
        case .failed: .red
        case .idle, .paused: .secondary
        }
    }

    var accessibilityLabel: String {
        switch self {
        case .attention: "Needs attention"
        case .running: "Running"
        case .idle: "Waiting"
        case .failed: "Last run failed"
        case .paused: "Paused"
        }
    }
}
