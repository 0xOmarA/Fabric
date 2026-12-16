import FabricTestScratchTesting
import Synchronization
import Testing

/// The reads a test makes of a collection the app produced: an element or row that is there is handed back, one past
/// the end fails the test with a sentence naming the collection and its length, and nothing traps.
struct CheckedReadsTests {
    /// The element at each offset is the collection's own, the first and the last included.
    @Test func anElementThatIsThereIsHandedBack() throws {
        let items = ["Show", "Mark as Read", "Quit"]

        let read = try (0..<3).map { try checked($0, of: items, "the Dock menu") }

        #expect(read == items)
    }

    /// An offset past the end, or before the start, records a sentence that names the collection and its length.
    @Test func anElementPastTheEndFailsWithASentence() throws {
        let items = ["Show"]

        let refused = Mutex<[String]>([])
        for index in [1, -1] {
            try withKnownIssue {
                _ = try checked(index, of: items, "the Dock menu")
            } matching: { issue in
                refused.withLock { $0 += issue.comments.map(\.rawValue) }
                return true
            }
        }

        #expect(refused.withLock { $0 } == ["the Dock menu has 1 element, so it has none at 1", "the Dock menu has 1 element, so it has none at -1"])
    }

    /// Every row of a table is a row, the last included; the count itself and anything below zero are not.
    @Test func onlyATablesOwnRowsAreRows() throws {
        let count = 3

        let rows = (0..<count).map { try? checkedRow($0, of: count, "the sidebar") }
        let refused = Mutex<[String]>([])
        for index in [count, -1] {
            try withKnownIssue {
                _ = try checkedRow(index, of: count, "the sidebar")
            } matching: { issue in
                refused.withLock { $0 += issue.comments.map(\.rawValue) }
                return true
            }
        }

        #expect(rows == [0, 1, 2])
        #expect(refused.withLock { $0 } == ["the sidebar has 3 rows, so it has no row 3", "the sidebar has 3 rows, so it has no row -1"])
    }
}
