import AppKit
import JugiCore
import JugiMenuCore

enum Mode {
    case app(stateFile: URL?)
    case dumpState
    case render(folder: URL)
    case usage

    // Cocoa takes each argument that starts with a single dash, such as -AppleLanguages "(en)", with the value after it.
    static let current: Mode = {
        let own = Array(CommandLine.arguments.dropFirst().prefix { !$0.hasPrefix("-") || $0.hasPrefix("--") })
        return switch (own.first, own.count) {
        case (nil, _): .app(stateFile: nil)
        case ("--dump-state", 1): .dumpState
        case ("--render", 2): .render(folder: URL(filePath: own[1], directoryHint: .isDirectory))
        case ("--state-file", 2): .app(stateFile: URL(filePath: own[1]))
        default: .usage
        }
    }()

    var stateFile: URL? {
        if case .app(let stateFile) = self { stateFile } else { nil }
    }
}

switch Mode.current {
case .app:
    JugiMenuApp.main()
case .dumpState:
    let setup = AppSetup.current()
    guard case .object(let keys) = setup.snapshot(launchd: setup.askLaunchd()).json else { exit(1) }
    // It asks macOS nothing about notifications or opening at login.
    let switches = switchesJSON(notificationsOn: setup.files.notificationsAreOn(), permission: nil, login: nil)
    print(JSONValue.object(keys + switches).serialized(expandedLevels: 1))
case .render(let folder):
    do {
        for picture in try render(to: folder, setup: .current()) {
            print(picture.path)
        }
    } catch {
        FileHandle.standardError.write(Data("JugiMenu: \(error)\n".utf8))
        exit(1)
    }
case .usage:
    FileHandle.standardError.write(Data("""
        usage: JugiMenu
               JugiMenu --dump-state
               JugiMenu --render <folder>
               JugiMenu --state-file <path>

        """.utf8))
    exit(64)
}
