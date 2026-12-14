import Foundation
import JugiCore
import UniformTypeIdentifiers

/// An app that opens conversations: macOS asks it to open the conversation's `.command` script, and it runs the script,
/// Terminal in a new window, and iTerm2 in a new tab of its front window, or in a new window when it has none.
public struct TerminalApp: Equatable, Sendable {
    /// The app's bundle identifier.
    public let id: String
    public let name: String
    public let url: URL

    public init(id: String, name: String, url: URL) {
        self.id = id
        self.name = name
        self.url = url
    }

    /// The app at `url`, named by its Info.plist or else by its file, or nil when it has no bundle identifier.
    init?(at url: URL) {
        let bundle = Bundle(url: url)
        guard let id = bundle?.bundleIdentifier else { return nil }
        let info = bundle?.infoDictionary
        let name = info?["CFBundleDisplayName"] as? String ?? info?["CFBundleName"] as? String
        self.init(id: id, name: name ?? url.deletingPathExtension().lastPathComponent, url: url)
    }

    /// The app at `url` when its Info.plist gives it the role Shell for a type of the conversation's script, which says
    /// that it runs such a file when it is asked to open it. Editors, such as TextEdit and Xcode, take the role Editor.
    static func runningScripts(at url: URL) -> TerminalApp? {
        // Foundation types, because bridging the document types of every app to Swift took most of a lookup.
        let documents = Bundle(url: url)?.object(forInfoDictionaryKey: "CFBundleDocumentTypes") as? NSArray ?? []
        let runs = documents.contains { document in
            guard let document = document as? NSDictionary, document["CFBundleTypeRole"] as? String == "Shell" else { return false }
            // As in LaunchServices, the types that a document type names override its extensions.
            let extensions = document["CFBundleTypeExtensions"] as? [String] ?? []
            let types = document["LSItemContentTypes"] as? [String] ?? extensions.compactMap { UTType(filenameExtension: $0)?.identifier }
            return types.contains { scriptTypes.contains($0.lowercased()) }
        }
        return runs ? TerminalApp(at: url) : nil
    }

    /// The types of the conversation's script: a `.command` file, a shell script, and an executable.
    static let scriptTypes: Set = ["com.apple.terminal.shell-script", "public.shell-script", "public.unix-executable"]
}

/// The terminal apps on this Mac that open conversations, and the one that opens them.
public struct Terminals: Equatable, Sendable {
    /// The entries of the menu's list after Same as macOS, in order: Terminal, then the other apps that run scripts by
    /// name.
    public let offered: [TerminalApp]
    /// The app that opens conversations when none is chosen.
    public let byDefault: TerminalApp
    /// The chosen app, while the list offers it.
    public let chosen: TerminalApp?
    /// What the panel says while the list does not offer the chosen app.
    public let notice: String?

    public var opener: TerminalApp { chosen ?? byDefault }
    /// The first entry of the menu's list, which forgets the choice.
    public var sameAsMacOS: String { "Same as macOS (\(byDefault.name))" }

    /// Terminal is part of macOS, so it is always offered.
    static let terminal = TerminalApp(
        id: "com.apple.Terminal", name: "Terminal", url: URL(filePath: "/System/Applications/Utilities/Terminal.app", directoryHint: .isDirectory)
    )

    /// `scriptRunners` are the apps on this Mac that run scripts, in the order that LaunchServices found them, `chosen` is
    /// what `TerminalChoice` keeps, and `handler` the bundle identifier of the app that macOS opens `.command` files with.
    /// The chosen app opens conversations while the list offers it. Otherwise the handler does when it runs scripts, and
    /// Terminal when it does not.
    public init(scriptRunners: [TerminalApp], chosen: TerminalChoice.Kept?, handler: String?) {
        var runners: [TerminalApp] = []
        for app in scriptRunners where !runners.contains(where: { $0.id == app.id }) {
            runners.append(app)
        }
        let terminal = runners.first { $0.id == Self.terminal.id } ?? Self.terminal
        let found = [terminal] + runners.filter { $0.id != terminal.id }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        let byDefault = found.first { $0.id == handler } ?? terminal
        let chosenApp = chosen.flatMap { kept in found.first { $0.id == kept.id } }
        offered = found
        self.byDefault = byDefault
        self.chosen = chosenApp
        notice = chosenApp != nil ? nil : chosen.map {
            "\($0.name) is not on this Mac or does not say that it runs scripts, so conversations open in \(byDefault.name)."
        }
    }
}

/// Finds the terminal apps as they are now: the choice that `choice` keeps, and what LaunchServices says. `handler`
/// gives the bundle identifier of the app that macOS opens a type of file with, and `apps` the apps that LaunchServices
/// says open a type of file in any role.
public struct TerminalLookup: Sendable {
    public let choice: TerminalChoice
    private let handler: @Sendable (UTType) -> String?
    private let apps: @Sendable (UTType) -> [URL]

    public init(choice: TerminalChoice, handler: @escaping @Sendable (UTType) -> String?, apps: @escaping @Sendable (UTType) -> [URL]) {
        self.choice = choice
        self.handler = handler
        self.apps = apps
    }

    /// `com.apple.terminal.shell-script` is the type of the conversation's `.command` script.
    public func now() -> Terminals {
        let runners = TerminalApp.scriptTypes.sorted().compactMap(UTType.init).flatMap(apps).compactMap(TerminalApp.runningScripts(at:))
        return Terminals(scriptRunners: runners, chosen: choice.read(), handler: UTType("com.apple.terminal.shell-script").flatMap(handler))
    }
}

/// The file that keeps the chosen terminal app, so that the choice lasts across launches. It is under the user's home,
/// which CFFIXED_USER_HOME moves for a test, where macOS would keep the app's preferences in the real home.
public struct TerminalChoice: Sendable {
    /// The chosen app's bundle identifier, and its name, for the notice when the list does not offer the app.
    public struct Kept: Equatable, Sendable {
        public let id: String
        public let name: String

        public init(id: String, name: String) {
            self.id = id
            self.name = name
        }
    }

    public let file: URL

    public init(userHome: URL) {
        file = userHome.appending(path: "Library/Application Support/io.github.dc7303.jugi.menu/terminal-app")
    }

    /// nil when nothing is chosen, or the file cannot be read. A file without a name names the app by its identifier.
    public func read() -> Kept? {
        let lines = (try? String(contentsOf: file, encoding: .utf8))?.split(whereSeparator: \.isNewline) ?? []
        let words = lines.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        guard let id = words.first else { return nil }
        return Kept(id: id, name: words.dropFirst().first ?? id)
    }

    /// Keeps `app`, or forgets the choice when it is nil.
    public func save(_ app: TerminalApp?) throws(StartError) {
        let files = FileManager.default
        do {
            if let app {
                try files.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data("\(app.id)\n\(app.name)\n".utf8).write(to: file, options: .atomic)
            } else if files.fileExists(atPath: file.path) {
                try files.removeItem(at: file)
            }
        } catch {
            throw StartError("jugi could not \(app == nil ? "forget" : "keep") the terminal app you chose: \(error.localizedDescription)")
        }
    }
}

extension Terminals {
    var json: JSONValue {
        .object([
            ("offered", .array(offered.map { .object([("name", .string($0.name)), ("id", .string($0.id))]) })),
            ("checked", .string(chosen?.name ?? sameAsMacOS)), ("opener", .string(opener.name)), ("notice", .optional(notice)),
        ])
    }
}
