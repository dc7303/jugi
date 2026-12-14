import JugiCore
import Testing

@Test func versionIsSemanticVersion() {
    #expect(jugiVersion.wholeMatch(of: #/\d+\.\d+\.\d+(?:-[0-9A-Za-z.-]+)?/#) != nil)
}
