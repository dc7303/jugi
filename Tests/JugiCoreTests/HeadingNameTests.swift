import Foundation
import JugiCore
import Testing

private func heading(_ id: String, _ name: String) -> Heading {
    Heading(id: HeadingID(id)!, name: name)
}

private func kept(_ headings: Heading...) -> Arrangement.Kept {
    Arrangement.Kept(Arrangement(loose: [try! JobID("loose")], headings: headings))
}

@Test func aNameGivesTheIDOfTheHeadingWithExactlyThatName() throws {
    let arranged = kept(heading("a1", "SRE"), heading("b2", "Daily reports"), heading("c3", "sre "))
    #expect(try arranged.heading(named: "SRE") == HeadingID("a1"))
    #expect(try arranged.heading(named: "Daily reports") == HeadingID("b2"))
    #expect(try arranged.heading(named: "sre ") == HeadingID("c3"))
}

@Test func aNameThatNoHeadingHasListsTheHeadings() {
    #expect(throws: HeadingNameError.noMatch(name: "sre", headings: ["SRE", "Reports", "Later"])) {
        try kept(heading("a1", "SRE"), heading("b2", "Reports"), heading("c3", "Later")).heading(named: "sre")
    }
    #expect(
        HeadingNameError.noMatch(name: "Ops", headings: ["SRE", "Reports", "Later"]).description
            == "The menu bar panel has no heading named 'Ops'. Its headings are 'SRE', 'Reports', and 'Later'."
    )
    #expect(
        HeadingNameError.noMatch(name: "Ops", headings: ["SRE", "Reports"]).description
            == "The menu bar panel has no heading named 'Ops'. Its headings are 'SRE' and 'Reports'."
    )
    #expect(
        HeadingNameError.noMatch(name: "Ops", headings: ["SRE"]).description
            == "The menu bar panel has no heading named 'Ops'. Its heading is 'SRE'."
    )
}

@Test func aNameThatTwoHeadingsHaveGivesNoHeading() {
    #expect(throws: HeadingNameError.several(name: "SRE", count: 2)) {
        try kept(heading("a1", "SRE"), heading("b2", "Reports"), heading("c3", "SRE")).heading(named: "SRE")
    }
}

@Test func withNoHeadingsNoNameGivesOne() {
    #expect(throws: HeadingNameError.noHeadings) { try kept().heading(named: "SRE") }
    #expect(throws: HeadingNameError.noHeadings) { try Arrangement.Kept().heading(named: "SRE") }
}

@Test func withNoFileThereAreNoHeadings() throws {
    try withTemporaryFolder { folder in
        #expect(throws: HeadingNameError.noHeadings) { try Store(home: folder).readArrangement().heading(named: "SRE") }
    }
}

@Test func aFileThatCannotBeReadGivesNoHeadingAndSaysWhy() throws {
    try withTemporaryFolder { folder in
        let store = Store(home: folder)
        try write("not JSON", to: store.arrangementFile)
        let problem = "\(store.arrangementFile.path): It is not an arrangement that jugi wrote."
        #expect(throws: HeadingNameError.unreadable(problem)) { try store.readArrangement().heading(named: "SRE") }
        #expect(HeadingNameError.unreadable(problem).description.hasPrefix("jugi cannot read the headings of the menu bar panel. \(problem) "))
    }
}

@Test func aNameFindsAHeadingInTheFileThatTheMenuBarAppWrote() throws {
    try withTemporaryFolder { folder in
        let store = Store(home: folder)
        try store.saveArrangement(Arrangement(headings: [heading("a1", "SRE"), heading("b2", "Reports")]))
        #expect(try store.readArrangement().heading(named: "Reports") == HeadingID("b2"))
    }
}
