import FabricSearch
import FabricTestScratchTesting
import FabricTestSearchQuality
import Testing

@Suite(.scratchDirectory)
struct ReaderContractTests {
    /// A first-page assertion. For the deep answer, only the first hit has a required position.
    private struct Question {
        /// Text as the person would type it.
        let query: String
        /// Expected event IDs in the required order.
        let first: [MessageID]
        /// Whether the expected IDs exhaust the first page.
        let exact: Bool
        /// Sort chosen for this search.
        let order: SearchSort

        /// A query with literal expected event IDs.
        init(_ query: String, _ first: [String], exact: Bool = true, order: SearchSort = .relevance) {
            self.query = query
            self.first = first.map(MessageID.init)
            self.exact = exact
            self.order = order
        }
    }

    /// The questions and their first-page contract.
    private static let questions: [Question] = [
        Question("search", ["whole-search"]),
        Question("harbor schedule", ["adjacent", "scattered"]),
        Question("launch checklist", ["buried"], exact: false),
        Question("budget in:#planning", ["budget-author", "budget-other-author", "budget-older"], order: .newest),
        Question("budget from:@ann", ["budget-author", "budget-other-room", "budget-older"], order: .newest),
        Question("budget on:2025-01-04", ["budget-author", "budget-other-author", "budget-other-room"], order: .newest),
        Question("budget in:#planning from:@ann on:2025-01-04", ["budget-author"], order: .newest),
        Question("budget in:#planning", ["budget-older", "budget-other-author", "budget-author"], order: .oldest),
        Question("checkin mentions:me", ["mention-viewer"]),
        Question("cafe", ["accented"]),
        Question("ZEPHYR", ["lowercase"]),
        Question("a", ["letter"]),
        Question("7", ["digit"]),
        Question("no-such-ticket", []),
    ]

    @Test func theShippedReaderReturnsTheExpectedFirstPages() async throws {
        try await ShippedSearch.withReader(SearchContractCorpus.make()) { reader in
            for question in Self.questions {
                let page = try await reader.page(question.query, sort: question.order)
                #expect(page.gap == nil, "query \(question.query)")
                let found = page.hits.map(\.message)
                if question.exact {
                    #expect(found == question.first, "query \(question.query)")
                    #expect(page.next == nil, "unexpected second page for \(question.query)")
                } else {
                    #expect(Array(found.prefix(question.first.count)) == question.first, "best answer for \(question.query)")
                    #expect(page.next != nil, "missing continuation for \(question.query)")
                }
            }
        }
    }
}
