import Foundation
import JugiCore
import JugiMenuCore
import os
import UniformTypeIdentifiers

let terminalID = "com.apple.Terminal"
let iTermID = "com.googlecode.iterm2"
let cmuxID = "com.cmuxterm.app"
let textEditID = "com.apple.TextEdit"
let iTermApp = URL(filePath: "/Applications/iTerm.app", directoryHint: .isDirectory)
let terminalOnly = Terminals(scriptRunners: [], chosen: nil, handler: terminalID)

/// An app bundle for `FakeMac`, with the document types of its Info.plist.
struct FakeApp {
    let id: String
    let name: String
    let file: String
    let documents: [[String: Any]]

    init(_ id: String, name: String, file: String? = nil, documents: [[String: Any]]) {
        self.id = id
        self.name = name
        self.file = file ?? name
        self.documents = documents
    }

    // Real apps, with the document types that their Info.plist declares.
    static var terminal: FakeApp {
        FakeApp(terminalID, name: "Terminal", documents: [
            editor("com.apple.terminal.session"), shell("com.apple.terminal.shell-script"), shell("public.unix-executable"),
        ])
    }
    static var iTerm: FakeApp {
        FakeApp(iTermID, name: "iTerm2", file: "iTerm", documents: [
            editor(extensions: "command", "tool", "sh", "zsh", "csh", "pl"), editor("public.folder"), shell("public.unix-executable"),
        ])
    }
    static var cmux: FakeApp {
        FakeApp(cmuxID, name: "cmux", documents: [shell("com.apple.terminal.shell-script"), shell("public.unix-executable")])
    }
    static var ghostty: FakeApp {
        FakeApp("com.mitchellh.ghostty", name: "Ghostty", documents: [editor(extensions: "command", "sh"), shell("public.unix-executable")])
    }
    static var rio: FakeApp { FakeApp("com.raphaelamorim.rio", name: "Rio", documents: [shell("public.unix-executable")]) }
    static var alacritty: FakeApp { FakeApp("org.alacritty", name: "Alacritty", documents: []) }
    static var textEdit: FakeApp { FakeApp(textEditID, name: "TextEdit", documents: [editor("public.plain-text", "public.rtf")]) }
    static var xcode: FakeApp { FakeApp("com.apple.dt.Xcode", name: "Xcode", documents: [editor("public.shell-script", "public.source-code")]) }

    static func shell(_ types: String...) -> [String: Any] { ["CFBundleTypeRole": "Shell", "LSItemContentTypes": types] }
    static func editor(_ types: String...) -> [String: Any] { ["CFBundleTypeRole": "Editor", "LSItemContentTypes": types] }
    static func editor(extensions: String...) -> [String: Any] { ["CFBundleTypeRole": "Editor", "CFBundleTypeExtensions": extensions] }
}

/// LaunchServices on a Mac whose apps a test installs and deletes as app bundles in `folder`. `handler` opens `.command`
/// scripts. Asked for the apps that open a type of file, it answers with every app installed, as LaunchServices lists
/// apps that open a type or a type it conforms to in any role, so the lookup has to tell them apart.
final class FakeMac: Sendable {
    let folder: URL
    private let handler: String?
    private let apps = OSAllocatedUnfairLock<[(id: String, url: URL)]>(initialState: [])

    init(in folder: URL, handler: String?) {
        self.folder = folder
        self.handler = handler
    }

    @discardableResult
    func install(_ app: FakeApp, in folder: URL? = nil) throws -> URL {
        try install(["CFBundleIdentifier": app.id, "CFBundleName": app.name, "CFBundleDocumentTypes": app.documents], file: app.file, in: folder)
    }

    /// Installs `<file>.app` with `info` in its Info.plist.
    @discardableResult
    func install(_ info: [String: Any], file: String, in folder: URL? = nil) throws -> URL {
        let url = (folder ?? self.folder).appending(component: "\(file).app", directoryHint: .isDirectory)
        try appBundle(info, at: url)
        let id = info["CFBundleIdentifier"] as? String ?? ""
        apps.withLock { $0.append((id, url)) }
        return url
    }

    func delete(_ id: String) {
        let deleted = apps.withLock { apps in
            defer { apps.removeAll { $0.id == id } }
            return apps.filter { $0.id == id }
        }
        for app in deleted { try? FileManager.default.removeItem(at: app.url) }
    }

    func terminals(userHome: URL) -> TerminalLookup {
        let apps = apps, handler = handler
        return TerminalLookup(choice: TerminalChoice(userHome: userHome)) { type in
            type.identifier == "com.apple.terminal.shell-script" ? handler : nil
        } apps: { _ in
            apps.withLock { $0.map(\.url) }
        }
    }
}

/// Writes an app bundle at `url` with `info` in its Info.plist.
func appBundle(_ info: [String: Any], at url: URL) throws {
    var info = info
    info["CFBundlePackageType"] = "APPL"
    let data = try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
    try FileManager.default.createDirectory(at: url.appending(component: "Contents"), withIntermediateDirectories: true)
    try data.write(to: url.appending(path: "Contents/Info.plist"))
}

func utc(_ text: String) -> Date {
    try! Date.ISO8601FormatStyle().parse(text)
}

func calendar(_ timeZone: String) -> Calendar {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: timeZone)!
    return calendar
}

func withTemporaryFolder(_ body: (URL) throws -> Void) throws {
    let folder = FileManager.default.temporaryDirectory.appending(component: "jugi-menu-tests-\(UUID().uuidString)", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    try body(folder)
}

func write(_ text: String, to file: URL) throws {
    try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data(text.utf8).write(to: file)
}

func executable(shell body: String, at url: URL) throws {
    try write("#!/bin/sh\n" + body + "\n", to: url)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
}

struct Failure: Error, CustomStringConvertible {
    let description: String

    init(_ description: String) {
        self.description = description
    }
}
