import FabricCore
import FabricStore
import FabricTestScratchTesting
import Testing

@testable import FabricSearch
@testable import FabricSearchEngine

/// The owner's report: "sometimes it would match if a letter is there" (M17, M24). A term of one letter finds the letter
/// as a word and as a compound's part, never a message only because one of its words reads as the letter's form; a
/// term of two letters keeps its forms. Runs the real analyser over a table of forms as the system gives them ("me"
/// and "my" read as "I", "an" as "a", "went" as "go").
@Suite(.scratchDirectory)
struct OneLetterTests {
    /// The analyser with the forms the system gives these words.
    private static let analyzer = SearchAnalyzer(forms: TableWordForms(table: ["me": "I", "my": "I", "an": "a", "went": "go"]))

    /// `i` finds "I" as a word and not "give me" or "my plan"; `a` finds "a plan" and not "an apple"; `x` finds "x-ray"
    /// and the camelCase part of "xRay", which the index holds as a part only. Mistake caught: a one-letter term keeping
    /// its forms (every "me", "my" and "an" listed), or losing its compound part.
    @Test func oneLetterFindsTheLetterAsAWordOrPartOnly() throws {
        // Arrange
        let fixture = try ReaderFixture(analyzer: Self.analyzer)
        try fixture.add("I wrote the plan", daysAgo: 1)
        try fixture.add("give me the plan", daysAgo: 2)
        try fixture.add("my plan is ready", daysAgo: 3)
        try fixture.add("a plan for friday", daysAgo: 4)
        try fixture.add("an apple a day", daysAgo: 5)
        try fixture.add("an apple only", daysAgo: 6)
        try fixture.add("the x-ray results", daysAgo: 7)
        try fixture.add("send the xRay now", daysAgo: 8)

        // Act
        let i = try fixture.page(Q.words("i"), sort: .newest)
        let a = try fixture.page(Q.words("a"), sort: .newest)
        let x = try fixture.page(Q.words("x"), sort: .newest)

        // Assert
        #expect(i.texts == ["I wrote the plan"])
        #expect(a.texts == ["a plan for friday", "an apple a day"])
        #expect(x.texts == ["the x-ray results", "send the xRay now"])
    }

    /// `go` finds "went" by its form (M17's own example), and Most Relevant ranks "go" itself first. Mistake caught: the
    /// one-letter rule cutting forms from a two-letter term.
    @Test func twoLettersKeepTheirForms() throws {
        // Arrange
        let fixture = try ReaderFixture(analyzer: Self.analyzer)
        try fixture.add("we went home early", daysAgo: 1)
        try fixture.add("time to go home", daysAgo: 2)
        try fixture.add("nothing here", daysAgo: 3)

        // Act
        let page = try fixture.page(Q.words("go"))

        // Assert
        #expect(page.texts == ["time to go home", "we went home early"])
    }
}
