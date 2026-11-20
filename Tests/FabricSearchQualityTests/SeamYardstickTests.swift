import FabricSearch
import FabricTestScratchTesting
import FabricTestSearchQuality
import Foundation
import Testing

/// The yardstick through the seam (`docs/research/search-spec-proposal.md#the-search-engine-contract`): the adapter that will measure the search
/// file's engine before the switch turns is proven on today's engine first, which must answer through the seam exactly
/// as it answers directly.
@Suite(.scratchDirectory)
struct SeamYardstickTests {
    /// Today's engine through the seam answers every question of the book, under each sort, with the same messages, in
    /// the same order and with the same marks as `TodaysSearch` over the same corpus. Both must find the planted
    /// answer to search, so parity alone cannot pass when both readers return nothing.
    @Test func todaysEngineThroughTheSeamAnswersAsTodaysSearch() async throws {
        // Arrange
        let corpus = try await SharedCorpus.corpus(.small)
        let direct = try await SharedRuns.today.value()
        let todays = try await TodaysSearch.make(corpus)
        let engine = try SeamSearch.make(over: todays, engines: MessageSearchEngines(choice: .blindIndex))

        // Act
        let throughSeam = try await YardstickRun.measure(engine, on: corpus)
        await todays.close()

        // Assert
        #expect(Set(throughSeam.answers.keys) == Set(direct.answers.keys))
        let differing = direct.answers.keys.sorted().filter { key in
            guard let seam = throughSeam.answers[key], let today = direct.answers[key] else {
                return true
            }
            return seam.relevant != today.relevant || seam.newest != today.newest || seam.oldest != today.oldest
                || seam.firstPageCoverage != today.firstPageCoverage
        }
        #expect(differing.isEmpty, "questions answered differently through the seam: \(differing.prefix(10))")
        let anchor = try #require(corpus.queries.first { $0.id == "q001" && $0.text == "search" })
        let expected = try #require(anchor.grades.first { $0.value == .answer }?.key)
        #expect(throughSeam.answers(to: anchor).relevant.contains { $0.message == expected })
        #expect(direct.answers(to: anchor).relevant.contains { $0.message == expected })
    }
}
