import FabricTestScratchTesting
import FabricTestSearchQuality
import Testing

@Suite(.scratchDirectory)
struct ReaderYardstickTests {
    /// The answers are literal IDs in SearchContractCorpus. The cases share one sealed file written by the real move.
    @Test func theShippedReaderReturnsTheExpectedFirstPages() async throws {
        // Arrange
        let engine = try await ShippedSearch.make(SearchContractCorpus.make())

        // Act
        var pages: [YardstickPage] = []
        do {
            for question in SearchContractCorpus.questions {
                pages.append(try await engine.page(YardstickRequest(query: question.query, order: question.order, after: nil)))
            }
        } catch {
            await engine.close()
            throw error
        }
        await engine.close()

        // Assert
        #expect(engine.gaps.isEmpty)
        for (question, page) in zip(SearchContractCorpus.questions, pages) {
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
