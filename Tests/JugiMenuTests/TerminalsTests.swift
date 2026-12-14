import Foundation
import JugiMenuCore
import Testing

/// A Mac with terminal apps, an app that declares no file, and editors that declare scripts.
private func macWithEveryKind(in folder: URL, handler: String? = terminalID) throws -> FakeMac {
    let mac = FakeMac(in: folder, handler: handler)
    for app in [FakeApp.terminal, .iTerm, .cmux, .ghostty, .rio, .alacritty, .textEdit, .xcode] {
        try mac.install(app)
    }
    return mac
}

@Test func theAppOffersEveryAppOnThisMacThatDeclaresThatItRunsScriptsWithTerminalFirst() throws {
    try withTemporaryFolder { folder in
        let terminals = try macWithEveryKind(in: folder).terminals(userHome: folder).now()
        #expect(terminals.offered.map(\.name) == ["Terminal", "cmux", "Ghostty", "iTerm2", "Rio"])
        #expect(terminals.offered.map(\.id) == [terminalID, cmuxID, "com.mitchellh.ghostty", iTermID, "com.raphaelamorim.rio"])
        #expect(terminals.offered.map(\.url.lastPathComponent) == ["Terminal.app", "cmux.app", "Ghostty.app", "iTerm.app", "Rio.app"])
    }
}

@Test(arguments: ["com.apple.terminal.shell-script", "public.shell-script", "public.unix-executable"])
func theRoleShellForAnyOfTheTypesOfTheScriptIsEnough(type: String) throws {
    try withTemporaryFolder { folder in
        let mac = FakeMac(in: folder, handler: nil)
        try mac.install(FakeApp("io.example.runner", name: "Runner", documents: [FakeApp.shell(type)]))
        try mac.install(FakeApp("io.example.editor", name: "Editor", documents: [FakeApp.editor(type)]))
        #expect(mac.terminals(userHome: folder).now().offered.map(\.name) == ["Terminal", "Runner"])
    }
}

@Test func theRoleShellForTheExtensionOfAScriptIsEnoughUnlessTheDocumentTypeNamesItsTypes() throws {
    try withTemporaryFolder { folder in
        let mac = FakeMac(in: folder, handler: nil)
        try mac.install(FakeApp("io.example.extension", name: "By extension", documents: [
            ["CFBundleTypeRole": "Shell", "CFBundleTypeExtensions": ["command"]],
        ]))
        // LaunchServices ignores the extensions of a document type that names its types.
        try mac.install(FakeApp("io.example.typed", name: "Typed", documents: [
            ["CFBundleTypeRole": "Shell", "LSItemContentTypes": ["public.plain-text"], "CFBundleTypeExtensions": ["command"]],
        ]))
        #expect(mac.terminals(userHome: folder).now().offered.map(\.name) == ["Terminal", "By extension"])
    }
}

@Test func terminalIsOfferedEvenWhenLaunchServicesFindsNoApp() throws {
    try withTemporaryFolder { folder in
        let terminals = FakeMac(in: folder, handler: terminalID).terminals(userHome: folder).now()
        #expect(terminals.offered.map(\.name) == ["Terminal"])
        #expect(terminals.offered.map(\.url.path) == ["/System/Applications/Utilities/Terminal.app"])
        #expect(terminals.opener.name == "Terminal")
    }
}

@Test func anAppIsOfferedOnceWhereLaunchServicesFirstFindsIt() throws {
    try withTemporaryFolder { folder in
        let mac = FakeMac(in: folder, handler: nil)
        let first = try mac.install(.cmux)
        try mac.install(.cmux, in: folder.appending(component: "Disk image", directoryHint: .isDirectory))
        let terminals = mac.terminals(userHome: folder).now()
        #expect(terminals.offered.map(\.name) == ["Terminal", "cmux"])
        #expect(terminals.offered.last?.url == first)
    }
}

@Test(arguments: [
    (["CFBundleDisplayName": "Shown", "CFBundleName": "Short"], "Shown"),
    (["CFBundleName": "Short"], "Short"),
    ([:], "File Name"),
])
func theListGivesAnAppTheBundleIdentifierAndTheNameThatItsInfoPlistGives(names: [String: String], name: String) throws {
    try withTemporaryFolder { folder in
        let mac = FakeMac(in: folder, handler: nil)
        var info: [String: Any] = names
        info["CFBundleIdentifier"] = "io.example.app"
        info["CFBundleDocumentTypes"] = [FakeApp.shell("public.unix-executable")]
        let url = try mac.install(info, file: "File Name")
        let app = try #require(mac.terminals(userHome: folder).now().offered.last)
        #expect(app.id == "io.example.app")
        #expect(app.name == name)
        #expect(app.url == url)
    }
}

@Test(arguments: [
    (terminalID, "Terminal"),
    (iTermID, "iTerm2"),
    (cmuxID, "cmux"),
    (textEditID, "Terminal"),
    (nil, "Terminal"),
] as [(String?, String)])
func byDefaultTheAppThatMacOSOpensCommandScriptsWithOpensConversationsWhenItIsOffered(handler: String?, opener: String) throws {
    try withTemporaryFolder { folder in
        let terminals = try macWithEveryKind(in: folder, handler: handler).terminals(userHome: folder).now()
        #expect(terminals.opener.name == opener)
        #expect(terminals.sameAsMacOS == "Same as macOS (\(opener))")
        #expect(terminals.chosen == nil)
        #expect(terminals.notice == nil)
    }
}

@Test func theChosenAppOpensConversations() throws {
    try withTemporaryFolder { folder in
        let lookup = try macWithEveryKind(in: folder).terminals(userHome: folder)
        try lookup.choice.save(lookup.now().offered.first { $0.id == cmuxID })
        let terminals = lookup.now()
        #expect(terminals.chosen?.name == "cmux")
        #expect(terminals.opener.url.lastPathComponent == "cmux.app")
        #expect(terminals.sameAsMacOS == "Same as macOS (Terminal)")
        #expect(terminals.offered.map(\.name) == ["Terminal", "cmux", "Ghostty", "iTerm2", "Rio"])
        #expect(terminals.notice == nil)
    }
}

@Test(arguments: [("org.alacritty", "Alacritty"), (textEditID, "TextEdit")])
func aChosenAppOnThisMacThatDoesNotSayThatItRunsScriptsIsNotOfferedAndTheDefaultOpensConversations(id: String, name: String) throws {
    try withTemporaryFolder { folder in
        let lookup = try macWithEveryKind(in: folder, handler: iTermID).terminals(userHome: folder)
        try lookup.choice.save(TerminalApp(id: id, name: name, url: folder.appending(component: "\(name).app", directoryHint: .isDirectory)))
        let terminals = lookup.now()
        #expect(terminals.offered.map(\.name) == ["Terminal", "cmux", "Ghostty", "iTerm2", "Rio"])
        #expect(terminals.chosen == nil)
        #expect(terminals.opener.name == "iTerm2")
        #expect(terminals.sameAsMacOS == "Same as macOS (iTerm2)")
        #expect(terminals.notice == "\(name) is not on this Mac or does not say that it runs scripts, so conversations open in iTerm2.")
    }
}

@Test func whenTheChosenAppIsGoneTheDefaultOpensConversationsAndThePanelNamesTheGoneApp() throws {
    try withTemporaryFolder { folder in
        let mac = try macWithEveryKind(in: folder, handler: iTermID)
        let lookup = mac.terminals(userHome: folder)
        try lookup.choice.save(lookup.now().offered.first { $0.id == cmuxID })
        mac.delete(cmuxID)
        let gone = lookup.now()
        #expect(gone.opener.name == "iTerm2")
        #expect(gone.chosen == nil)
        #expect(gone.offered.map(\.name) == ["Terminal", "Ghostty", "iTerm2", "Rio"])
        #expect(gone.notice == "cmux is not on this Mac or does not say that it runs scripts, so conversations open in iTerm2.")
    }
}

@Test func theChoiceIsKeptInAFileUnderTheUserHomeUntilItIsForgotten() throws {
    try withTemporaryFolder { userHome in
        let choice = TerminalChoice(userHome: userHome)
        #expect(choice.read() == nil)
        try choice.save(TerminalApp(id: iTermID, name: "iTerm2", url: iTermApp))
        #expect(choice.read() == TerminalChoice.Kept(id: iTermID, name: "iTerm2"))
        let file = userHome.appending(path: "Library/Application Support/io.github.dc7303.jugi.menu/terminal-app")
        #expect(try String(contentsOf: file, encoding: .utf8) == "\(iTermID)\niTerm2\n")
        try choice.save(nil)
        #expect(choice.read() == nil)
        #expect(!FileManager.default.fileExists(atPath: file.path))
        try choice.save(nil)
        // A file without a name names the app by its bundle identifier.
        try write("io.example.gone\n", to: file)
        #expect(choice.read() == TerminalChoice.Kept(id: "io.example.gone", name: "io.example.gone"))
    }
}

@Test func aChoiceThatCannotBeKeptSaysWhy() throws {
    try withTemporaryFolder { userHome in
        try write("", to: userHome.appending(component: "Library"))
        let error = #expect(throws: StartError.self) {
            try TerminalChoice(userHome: userHome).save(TerminalApp(id: iTermID, name: "iTerm2", url: iTermApp))
        }
        #expect(error?.description.hasPrefix("jugi could not keep the terminal app you chose: ") == true)
    }
}

@Test func aChoiceThatCannotBeForgottenSaysSo() throws {
    try withTemporaryFolder { userHome in
        let choice = TerminalChoice(userHome: userHome)
        try choice.save(TerminalApp(id: iTermID, name: "iTerm2", url: iTermApp))
        let folder = choice.file.deletingLastPathComponent().path
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder) }
        let error = #expect(throws: StartError.self) { try choice.save(nil) }
        #expect(error?.description.hasPrefix("jugi could not forget the terminal app you chose: ") == true)
        #expect(choice.read()?.id == iTermID)
    }
}
