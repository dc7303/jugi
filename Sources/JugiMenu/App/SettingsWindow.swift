import AppKit
import JugiMenuCore
import ServiceManagement
import SwiftUI

/// The Settings window, a window of its own as the job form is, because the panel closes when it loses focus.
@MainActor
final class SettingsWindow {
    private var window: NSWindow?
    private var becameKey: (any NSObjectProtocol)?

    /// Shows the window, or brings it to the front when it is open already.
    func show(model: AppModel) {
        let window = self.window ?? make(model: model)
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
    }

    private func make(model: AppModel) -> NSWindow {
        // Keep the default sizingOptions. SwiftUI already sizes this window to the view, and with .preferredContentSize
        // AppKit sizes it too: the two never agree, and AppKit ends the app (scripts/live/settings-window.sh).
        let hosting = NSHostingController(rootView: SettingsView(model: model))
        let window = NSWindow(contentViewController: hosting)
        window.styleMask = [.titled, .closable]
        window.title = "jugi Settings"
        window.isReleasedWhenClosed = false
        // The window takes the view's size only at its next layout, which is too late to center it.
        window.setContentSize(hosting.view.fittingSize)
        window.center()
        // What macOS allows and the terminal apps on this Mac may have changed since the window last came to the front.
        becameKey = NotificationCenter.default.addObserver(forName: NSWindow.didBecomeKeyNotification, object: window, queue: .main) {
            [weak model] _ in
            MainActor.assumeIsolated {
                model?.readSwitches()
                model?.reload()
            }
        }
        self.window = window
        return window
    }
}

struct SettingsView: View {
    let model: AppModel

    var body: some View {
        let terminals = model.snapshot.terminals
        Form {
            Section {
                notifications
                problem(.notifications)
                Toggle(isOn: Binding { model.loginStatus?.isOn == true } set: { model.turnOpenAtLogin($0) }) {
                    Text("Start at login")
                    Text("Brings back the menu bar icon and notifications after a restart.\nScheduled jobs run either way.")
                }
                .toggleStyle(.switch)
                .disabled(model.loginStatus == nil)
                if let note = model.loginStatus?.note {
                    LabeledContent {
                        Button("Open Login Items") { SMAppService.openSystemSettingsLoginItems() }
                    } label: {
                        Text(note)
                    }
                }
                problem(.openAtLogin)
                LabeledContent("Open conversations in") {
                    Menu(terminals.chosen?.name ?? terminals.sameAsMacOS) { TerminalMenu(model: model) }
                        .fixedSize()
                }
                if let notice = terminals.notice {
                    Text(notice).foregroundStyle(.secondary)
                }
                problem(.chooseTerminal)
            }
        }
        .formStyle(.grouped)
        .scrollDisabled(true)
        .frame(width: 460)
        .fixedSize(horizontal: false, vertical: true)
    }

    /// While macOS does not allow notifications, the switch would change nothing, so what to change and where shows instead.
    @ViewBuilder
    private var notifications: some View {
        if model.notificationPermission == .refused {
            LabeledContent {
                EmptyView()
            } label: {
                Text("Notifications")
                Text("When a run is blocked, fails, or times out, or automatic runs stop working.")
                Text("macOS does not allow jugi's notifications. Allow them in System Settings > Notifications > Jugi.")
                    .font(.body)
                    .foregroundStyle(.primary)
            }
        } else {
            Toggle(isOn: Binding { model.notificationsOn } set: { model.turnNotifications($0) }) {
                Text("Notifications")
                Text("When a run is blocked, fails, or times out, or automatic runs stop working.")
            }
            .toggleStyle(.switch)
            .disabled(model.notificationPermission == nil)
        }
    }

    /// The banner about a setting also shows under it, because the panel that shows the banner is closed.
    @ViewBuilder
    private func problem(_ action: Banner.Action) -> some View {
        if let banner = model.banner, banner.action == action {
            Text(banner.text).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// The items of Open conversations in. Each entry chooses its app whenever it is picked, also while it is checked,
/// which a Picker does not promise.
struct TerminalMenu: View {
    let model: AppModel

    var body: some View {
        let terminals = model.snapshot.terminals
        entry(terminals.sameAsMacOS, checked: terminals.chosen == nil, choosing: nil)
        ForEach(terminals.offered, id: \.id) { app in
            entry(app.name, checked: app.id == terminals.chosen?.id, choosing: app)
        }
    }

    private func entry(_ title: String, checked: Bool, choosing app: TerminalApp?) -> some View {
        Toggle(title, isOn: Binding { checked } set: { _ in model.chooseTerminal(app) })
    }
}
