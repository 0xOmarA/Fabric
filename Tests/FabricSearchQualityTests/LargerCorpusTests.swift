import FabricTestScratchTesting
import FabricTestSearchQuality
import Testing

/// The 100,000 and 1,000,000 corpora, run only when `FABRIC_SEARCH_YARDSTICK_SIZES` asks (`100k` in the lead's check,
/// `1m` on request): the truth holds at that size, and a first page costs today's search no more work there than at
/// 10,000 (the budget of spec P2 and DC 17, by counted work, never a clock).
@Suite(.scratchDirectory, .enabled(if: !SharedCorpus.requestedLargeSizes.isEmpty))
struct LargerCorpusTests {
    /// Mistake: planted messages or grades that depend on the size. At the larger size the questions, their grades and
    /// their planted messages are those of the 10,000 corpus.
    @Test(arguments: SharedCorpus.requestedLargeSizes)
    func theTruthIsTheSameAtTheLargerSize(_ size: CorpusSize) async throws {
        // Arrange
        let small = try await SharedCorpus.corpus(.small)

        // Act
        let large = try await SharedCorpus.corpus(size)

        // Assert
        #expect(large.messages.count == size.messages)
        #expect(large.queries.map(\.text) == small.queries.map(\.text))
        #expect(large.queries.map(\.grades) == small.queries.map(\.grades))
        #expect(large.messages.filter { $0.id.raw.hasPrefix("p") } == small.messages.filter { $0.id.raw.hasPrefix("p") })
    }

    /// Today's first page of every question at the larger size examines at most twice the candidates (and a page more)
    /// it examines at 10,000: work that grows with the corpus is a first page that misses the budget at a million.
    @Test(arguments: SharedCorpus.requestedLargeSizes)
    func todaysFirstPageWorkDoesNotGrowWithTheCorpus(_ size: CorpusSize) async throws {
        // Arrange
        let small = try await SharedCorpus.corpus(.small)
        let large = try await SharedCorpus.corpus(size)
        let smallEngine = try await TodaysSearch.make(small)
        let largeEngine = try await TodaysSearch.make(large)

        // Act
        var grown: [String] = []
        for query in small.queries {
            let before = try await smallEngine.page(YardstickRequest(query: query.text)).work
            let after = try await largeEngine.page(YardstickRequest(query: query.text)).work
            if after.examined > 2 * before.examined + TruthEngine.pageSize {
                grown.append("\(query.id) \"\(query.text)\": \(before.examined) → \(after.examined) examined, \(before.steps) → \(after.steps) steps")
            }
        }

        // Assert
        TodaysSearchTests.judgeWork(grown)
    }
}
