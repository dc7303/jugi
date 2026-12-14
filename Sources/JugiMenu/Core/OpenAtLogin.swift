import Foundation

/// What macOS says about opening the app at login, as `SMAppService.Status` says it.
public enum LoginItemStatus: String, Sendable {
    case notRegistered
    case enabled
    case requiresApproval
    /// macOS cannot find the app, as for a `JugiMenu` that runs outside `Jugi.app`.
    case notFound

    /// The switch is on while macOS has the app among the items that it opens at login, also while macOS waits for the
    /// person to allow it there.
    public var isOn: Bool {
        self == .enabled || self == .requiresApproval
    }

    /// What the Settings window says under the switch.
    public var note: String? {
        self == .requiresApproval ? "Allow Jugi under Login Items in System Settings > General." : nil
    }
}

/// macOS's record of the app as an item that it opens at login, which tests and the state file aid replace.
public protocol LoginItem {
    var status: LoginItemStatus { get }
    func register() throws
    func unregister() throws
}

extension LoginItem {
    /// Makes macOS open the app at login, or stop, unless the switch already shows what `on` asks. Throws the banner's
    /// words with macOS's reason when macOS refuses.
    public func turn(_ on: Bool) throws(StartError) {
        guard on != status.isOn else { return }
        do {
            if on {
                try register()
            } else {
                try unregister()
            }
        } catch {
            throw StartError("macOS did not \(on ? "let jugi open" : "stop opening jugi") at login: \(error.localizedDescription)")
        }
    }
}
