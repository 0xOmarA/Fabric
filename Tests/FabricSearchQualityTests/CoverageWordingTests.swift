import FabricTestScratchTesting
import FabricTestSearchQuality
import Testing

/// The reference words of the coverage note (spec 4.2, C4 to C6) say what the spec's examples say, and the freshness
/// scenario (P5, C9) catches an index that does not apply changes.
@Suite(.scratchDirectory)
struct CoverageWordingTests {
    /// The clock of the corpus.
    private static let clock = ViewerClock(timeZone: "Europe/Berlin")

    /// Noon of `year`-`month`-`day` on the clock.
    private static func noon(_ year: Int, _ month: Int, _ day: Int) -> Int64 {
        clock.time(of: CivilDay(year: year, month: month, day: day), minute: 720)
    }

    /// Mistake: a note in other words than the spec's table (a plural lost, the date in another form, a line for a
    /// state that does not hold). The reference gives the spec's examples word for word, and nothing when the scope is
    /// whole (C5).
    @Test func theNoteSaysWhatTheSpecSays() async throws {
        // Arrange
        let now = Self.noon(2026, 11, 16)
        let history = (0..<3).map { YardstickCoverage(conversation: ConversationID($0), searchedBackTo: Self.noon(2024, 3, 12 + $0), waitingForKeys: 0, neverReadable: 0) }
        let keys = [
            YardstickCoverage(conversation: ConversationID(5), searchedBackTo: nil, waitingForKeys: 7, neverReadable: 0),
            YardstickCoverage(conversation: ConversationID(6), searchedBackTo: nil, waitingForKeys: 5, neverReadable: 0),
        ]
        let never = [YardstickCoverage(conversation: ConversationID(7), searchedBackTo: nil, waitingForKeys: 0, neverReadable: 40)]

        // Act
        let lines = CoverageWording.lines(for: history + keys + never, clock: Self.clock, now: now)
        let thisYear = CoverageWording.lines(for: [history[0]], clock: Self.clock, now: Self.noon(2024, 11, 1))
        let one = CoverageWording.lines(
            for: [YardstickCoverage(conversation: ConversationID(8), searchedBackTo: nil, waitingForKeys: 1, neverReadable: 0)], clock: Self.clock,
            now: now)
        let limit = CoverageWording.limit(
            of: YardstickCoverage(conversation: ConversationID(1), searchedBackTo: Self.noon(2024, 3, 12), waitingForKeys: 12, neverReadable: 0),
            clock: Self.clock)

        // Assert
        #expect(
            lines == [
                "Searched back to March 2024 in 3 conversations. Older messages are still downloading.",
                "12 messages in 2 conversations can't be read yet, so they weren't searched.",
                "40 messages in 1 conversation can't be decrypted, so they weren't searched.",
            ])
        #expect(thisYear == ["Searched back to 12 March in 1 conversation. Older messages are still downloading."])
        #expect(one == ["1 message in 1 conversation can't be read yet, so they weren't searched."])
        #expect(limit == ["Searched back to 12 March 2024", "12 messages can't be read yet"])
        #expect(CoverageWording.lines(for: [], clock: Self.clock, now: now) == [])
    }

    /// Mistake: an index that keeps what it was built from (edits, deletions and keys never reach it). The freshness
    /// scenario passes for an index that applies every change and names each change a stale index misses.
    @Test func theFreshnessScenarioCatchesAStaleIndex() async throws {
        // Arrange
        let corpus = try await SharedCorpus.corpus(.small)

        // Act
        let fresh = try await Freshness.violations(of: WordIndexEngine(corpus: corpus), on: corpus)
        let stale = try await Freshness.violations(of: WordIndexEngine(corpus: corpus, stale: true), on: corpus)

        // Assert
        #expect(fresh == [])
        #expect(
            stale == [
                "an edited message is still found by its old words", "an edited message is not found by its new words",
                "a message decrypted later is not found",
            ])
    }
}
