import FabricCore
import FabricStore
import FabricTestScratchTesting
import Foundation
import Testing

@testable import FabricSearch
@testable import FabricSearchEngine

/// "Most Relevant" on a plain search file: R10's four worked pairs as the spec writes them, R4's and R5's examples,
/// and the deliberate mistakes each guards against (spec 3.2, 3.3).
///
/// The stand-in analyser grades a plain word 9 (the same word folded) where the spec's pairs count 10 (the same
/// word with the same accents): the token scheme cannot tell "cafe" typed for "cafe" from "cafe" typed for "café"
/// (the analyser's to settle). Every pair below compares a word with another form or with itself, so the order is
/// the spec's; the scores asserted are R10 with 9.
@Suite(.scratchDirectory)
struct RelevanceOrderTests {
    /// R10 pair 1: `budget` a year old (9 − 8.5) after `budgeting` today (7 − 0): recency beats one grade of match
    /// quality across a year. Mistake caught: age left out, or quality weighed above a year's age.
    @Test func pairOneAYearOldWordAfterTodaysInflection() throws {
        // Arrange
        let fixture = try ReaderFixture()
        try fixture.add("the budget is final", daysAgo: 365)
        try fixture.add("we are budgeting now", daysAgo: 0)

        // Act
        let page = try fixture.page(Q.words("budget"))

        // Assert
        #expect(page.texts == ["we are budgeting now", "the budget is final"])
        #expect(page.hits.map(\.score) == [7, 9 - log2(366)])
    }

    /// R10 pair 2: `budget` a week old (9 − 3) before `budgeting` a week old (7 − 3). Mistake caught: the grade of
    /// an inflection equal to a word's.
    @Test func pairTwoTheWordBeforeItsInflectionAtTheSameAge() throws {
        // Arrange
        let fixture = try ReaderFixture()
        try fixture.add("budget is final", daysAgo: 7)
        try fixture.add("budgeting is hard", daysAgo: 7)

        // Act
        let page = try fixture.page(Q.words("budget"))

        // Assert
        #expect(page.texts == ["budget is final", "budgeting is hard"])
        #expect(page.hits.map(\.score) == [9 - 3, 7 - 3])
    }

    /// R10 pair 3: `release notes` adjacent a month old (9 + 6 − 5) before the two words scattered today (9 + 0).
    /// Mistake caught: closeness left out.
    @Test func pairThreeAdjacentAMonthOldBeforeScatteredToday() throws {
        // Arrange
        let fixture = try ReaderFixture()
        let filler = Array(repeating: "word", count: 40).joined(separator: " ")
        try fixture.add("the release notes are out", daysAgo: 30)
        try fixture.add("release is friday \(filler) meeting notes", daysAgo: 0)

        // Act
        let page = try fixture.page(Q.words("release", "notes"))

        // Assert
        #expect(page.texts.first == "the release notes are out")
        #expect(page.hits.map(\.score) == [9 + 6 - log2(31), 9])
    }

    /// R10 pair 4: `standup` in a conversation used daily, a month old (9 + 3 − 5), before one never opened, a week
    /// old (9 − 3). Mistake caught: the use facts not read.
    @Test func pairFourAUsedConversationAMonthOldBeforeAnUnusedOneAWeekOld() throws {
        // Arrange
        let fixture = try ReaderFixture()
        try fixture.add("standup at ten", daysAgo: 30, room: ReaderFixture.daily)
        try fixture.add("standup moved", daysAgo: 7, room: ReaderFixture.quiet)

        // Act
        let page = try fixture.page(Q.words("standup"), use: ReaderFixture.someUse)

        // Assert
        #expect(page.texts == ["standup at ten", "standup moved"])
        #expect(page.hits.map(\.score) == [9 + 3 - log2(31), 9 - 3])
    }

    /// R4: a message's quality is its weakest term's. For `budget plan`, both words whole first; then the two
    /// messages with one inflected word each, newer first (R9). Mistake caught: the grade read from the wrong term
    /// (the first term's, or the best term's), which puts "budget planning" level with the first.
    @Test func qualityIsTheWeakestTermsGrade() throws {
        // Arrange
        let fixture = try ReaderFixture()
        let hour = 1.0 / 24
        try fixture.add("budget plan", daysAgo: 3 * hour)
        try fixture.add("budget planning", daysAgo: 2 * hour)
        try fixture.add("budgeting plan", daysAgo: hour)

        // Act
        let page = try fixture.page(Q.words("budget", "plan"))

        // Assert
        #expect(page.texts == ["budget plan", "budgeting plan", "budget planning"])
    }

    /// R4's examples: `deploy plan` puts "deploy plan for Friday" before "deploying the planned fix"; `deploy*`
    /// puts "deploy now" before "deploying now" before "deployment now". Mistake caught: a beginning graded as a
    /// whole word.
    @Test func wordsBeforeFormsBeforeBeginnings() throws {
        // Arrange
        let fixture = try ReaderFixture()
        try fixture.add("deploy plan for friday", daysAgo: 1)
        try fixture.add("deploying the planned fix", daysAgo: 1)
        try fixture.add("deployment now", daysAgo: 2)
        try fixture.add("deploying now", daysAgo: 2)
        try fixture.add("deploy now", daysAgo: 2)

        // Act
        let both = try fixture.page(Q.words("deploy", "plan"))
        let beginning = try fixture.page(Q.all(Q.require(.term("deploy", beginning: true)), Q.require(.term("now", beginning: false))))

        // Assert
        #expect(both.texts == ["deploy plan for friday", "deploying the planned fix"])
        #expect(beginning.texts == ["deploy now", "deploying now", "deployment now"])
    }

    /// R5: adjacent in order (6) before within eight words in order (4) before within eight in any order (3) before
    /// anywhere (0). The older of each pair is the closer, so recency alone would reverse every pair. Mistake caught:
    /// closeness that ignores order, which levels "release the old notes" with "notes on the release".
    @Test func closenessOrdersAdjacentThenInOrderThenAnyOrderThenAnywhere() throws {
        // Arrange
        let fixture = try ReaderFixture()
        let filler = Array(repeating: "word", count: 40).joined(separator: " ")
        try fixture.add("the release notes are out", daysAgo: 4)
        try fixture.add("release the old notes", daysAgo: 3)
        try fixture.add("notes on the release", daysAgo: 2)
        try fixture.add("release is friday \(filler) meeting notes", daysAgo: 1)

        // Act
        let page = try fixture.page(Q.words("release", "notes"))

        // Assert
        #expect(page.texts == ["the release notes are out", "release the old notes", "notes on the release", "release is friday \(filler) meeting notes"])
        #expect(page.hits.map { $0.score + log2(1 + Double(ReaderFixture.now - $0.record.key.milliseconds) / Double(ReaderFixture.day)) }.map { $0.rounded() } == [15, 13, 12, 9])
    }

    /// R8 and the marks: a known person's message (2) before a stranger's, a pinned one (1) and one's own (1) before
    /// a plain one, all at the same age otherwise. Mistake caught: a context signal not counted.
    @Test func personPinsAndOwnMessagesCount() throws {
        // Arrange
        let fixture = try ReaderFixture()
        try fixture.add("budget alpha", daysAgo: 1, sender: ReaderFixture.bob)
        try fixture.add("budget beta", daysAgo: 1.5, sender: ReaderFixture.ann)
        try fixture.add("budget gamma", daysAgo: 1.5, sender: ReaderFixture.bob, kinds: [.pin])
        try fixture.add("budget delta", daysAgo: 1.5, sender: ReaderFixture.me)

        // Act
        let page = try fixture.page(Q.words("budget"), use: ReaderFixture.someUse)

        // Assert
        #expect(page.texts.first == "budget beta")
        #expect(page.texts.last == "budget alpha")
        #expect(Set(page.texts[1...2]) == ["budget gamma", "budget delta"])
    }
}
