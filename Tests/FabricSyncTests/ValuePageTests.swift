import FabricSync
import Testing

/// Repository value pages (DC 1.2, backbone 6.5).
struct ValuePageTests {
    /// Rows fetched with the probe limit: one row beyond the limit makes the page report more rows after its
    /// last item, and the extra row is not shown.
    @Test func rowBeyondTheLimitMakesThePageReportMoreAfterItsLastItem() throws {
        // Arrange
        let limit = try PageLimit(3)

        // Act
        let page = ValuePage(fetched: [10, 20, 30, 40], limit: limit) { $0 }

        // Assert
        #expect(page.items == [10, 20, 30])
        #expect(page.continuation == .more(after: 30))
        #expect(limit.probe == 4)
    }

    /// Rows within the limit make the last page, and an empty fetch is an empty last page.
    @Test func rowsWithinTheLimitMakeTheLastPage() throws {
        // Arrange
        let limit = try PageLimit(3)

        // Act
        let full = ValuePage(fetched: [1, 2, 3], limit: limit) { $0 }
        let empty = ValuePage(fetched: [Int](), limit: limit) { $0 }

        // Assert
        #expect(full.items == [1, 2, 3])
        #expect(full.continuation == .end)
        #expect(empty.items.isEmpty)
        #expect(empty.continuation == .end)
    }

    /// A page holds 1 to 500 rows; zero and 501 are refused.
    @Test func pageLimitOutsideOneToFiveHundredIsRefused() throws {
        // Arrange
        let candidates = [0, 1, 500, 501]

        // Act
        let results = candidates.map { value in Result { () throws(PageLimitError) in try PageLimit(value).value } }

        // Assert
        #expect(try results[1].get() == 1)
        #expect(try results[2].get() == 500)
        #expect(throws: PageLimitError.outOfRange(0)) { try results[0].get() }
        #expect(throws: PageLimitError.outOfRange(501)) { try results[3].get() }
    }
}
