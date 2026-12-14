import AppKit
import JugiMenuCore
import ServiceManagement
import UserNotifications

/// macOS's notification center. Only an app in a bundle has one: `UNUserNotificationCenter.current()` stops a
/// `JugiMenu` that runs outside `Jugi.app`.
struct SystemNotifier: Notifier {
    func permission() async -> NotificationPermission {
        switch await UNUserNotificationCenter.current().notificationSettings().authorizationStatus {
        case .notDetermined: .notAsked
        case .authorized, .provisional: .allowed
        default: .refused
        }
    }

    func ask() async throws -> Bool {
        try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
    }

    func post(_ alert: Alert) async throws {
        let content = UNMutableNotificationContent()
        content.title = alert.title
        content.body = alert.body
        content.sound = .default
        try await UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: alert.id, content: content, trigger: nil))
    }
}

/// Opens the panel when the person clicks one of jugi's notifications.
final class NotificationClicks: NSObject, UNUserNotificationCenterDelegate {
    /// Shows the notification also while the app is active, as when the panel is open, where macOS would drop it.
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .list, .sound]
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        await NotificationClick.now().perform()
    }
}

/// What a click on one of jugi's notifications does. SwiftUI has no call that opens the panel of a `MenuBarExtra`, so
/// the app clicks the icon's button, which AppKit keeps in a window of its own. When the menu bar has no room for the
/// icon, or the person hid it, that window is off screen, and the app only comes forward. It also only comes forward
/// while the panel is open, because a click on the icon would close it.
enum NotificationClick: String {
    case panel
    case forward

    @MainActor
    static func now() -> NotificationClick {
        !panelShows() && iconButton() != nil ? .panel : .forward
    }

    @MainActor
    func perform() {
        let button = self == .panel ? Self.iconButton() : nil
        NSApp.activate()
        button?.performClick(nil)
    }

    /// Whether the panel's window is on screen. Whether jugi is the active app does not say, because macOS may make it
    /// active before the click reaches it. SwiftUI has no API for that window, so the app finds it by its class name.
    @MainActor
    private static func panelShows() -> Bool {
        NSApp.windows.contains { $0.isVisible && $0.className.contains("MenuBarExtraWindow") }
    }

    @MainActor
    private static func iconButton() -> NSStatusBarButton? {
        for window in NSApp.windows where window.isVisible && window.occlusionState.contains(.visible) {
            if let button = window.contentView.flatMap(statusBarButton) { return button }
        }
        return nil
    }

    @MainActor
    private static func statusBarButton(in view: NSView) -> NSStatusBarButton? {
        if let button = view as? NSStatusBarButton { return button }
        return view.subviews.lazy.compactMap(statusBarButton).first
    }
}

/// macOS's record of `Jugi.app` as an item that it opens at login.
struct SystemLoginItem: LoginItem {
    var status: LoginItemStatus {
        switch SMAppService.mainApp.status {
        case .notRegistered: .notRegistered
        case .enabled: .enabled
        case .requiresApproval: .requiresApproval
        case .notFound: .notFound
        @unknown default: .notFound
        }
    }

    func register() throws {
        try SMAppService.mainApp.register()
    }

    func unregister() throws {
        try SMAppService.mainApp.unregister()
    }
}
