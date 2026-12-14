import Foundation
import JugiMenuCore
import Testing

/// Stands in for macOS's login items: it keeps the status that its calls leave, and fails each call with `failure`.
private final class LoginItems: LoginItem {
    var status: LoginItemStatus
    private(set) var calls: [String] = []
    private let failure: (any Error)?

    init(_ status: LoginItemStatus, failure: (any Error)? = nil) {
        self.status = status
        self.failure = failure
    }

    func register() throws {
        calls.append("register")
        if let failure { throw failure }
        status = .enabled
    }

    func unregister() throws {
        calls.append("unregister")
        if let failure { throw failure }
        status = .notRegistered
    }
}

private let denied = NSError(domain: "SMAppServiceErrorDomain", code: 1, userInfo: [NSLocalizedDescriptionKey: "Operation not permitted"])

@Test(arguments: [
    (LoginItemStatus.notRegistered, false, nil),
    (.enabled, true, nil),
    (.requiresApproval, true, "Allow Jugi under Login Items in System Settings > General."),
    (.notFound, false, nil),
] as [(LoginItemStatus, Bool, String?)])
func theLoginSwitchShowsWhatMacOSSays(_ status: LoginItemStatus, isOn: Bool, note: String?) {
    #expect(status.isOn == isOn)
    #expect(status.note == note)
}

@Test func turningTheSwitchOnRegistersTheAppAndOffUnregistersIt() throws {
    let items = LoginItems(.notRegistered)
    try items.turn(true)
    #expect(items.status == .enabled)
    try items.turn(false)
    #expect(items.status == .notRegistered)
    #expect(items.calls == ["register", "unregister"])
}

@Test(arguments: [(LoginItemStatus.enabled, true), (.requiresApproval, true), (.notRegistered, false), (.notFound, false)])
func turningTheSwitchToWhatMacOSAlreadyDoesChangesNothing(_ status: LoginItemStatus, on: Bool) throws {
    let items = LoginItems(status)
    try items.turn(on)
    #expect(items.calls == [])
    #expect(items.status == status)
}

@Test func whenMacOSRefusesTheBannerSaysWhy() {
    let off = LoginItems(.notRegistered, failure: denied)
    #expect(throws: StartError("macOS did not let jugi open at login: Operation not permitted")) { try off.turn(true) }
    let on = LoginItems(.enabled, failure: denied)
    #expect(throws: StartError("macOS did not stop opening jugi at login: Operation not permitted")) { try on.turn(false) }
}
