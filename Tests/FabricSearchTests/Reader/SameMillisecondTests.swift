import FabricCore
import FabricStore
import FabricTestScratchTesting
import Synchronization
import Testing

@testable import FabricSearch
@testable import FabricSearchEngine

/// R9: messages of the same millisecond come in the order they were stored (their tie), the same way under all three
/// sorts, and paging through such a group neither repeats nor skips. The yardstick's pair "lychee" (two identical
/// messages at one instant) is the first test.
@Suite(.scratchDirectory)
struct SameMillisecondTests {
    /// Two identical messages sent in the same millisecond: the first stored comes first under Most Relevant, Newest
    /// and Oldest. Mistake caught: equal scores ordered by key descending (the later tie first), or Newest listing a
    /// millisecond backwards.
    @Test func twoIdenticalMessagesInOneMillisecondKeepTheirOrderInEverySort() throws {
        // Arrange
        let fixture = try ReaderFixture()
        let first = try fixture.add("lychee box in the kitchen", daysAgo: 3)
        let second = try fixture.add("lychee box in the kitchen", daysAgo: 3)

        // Act
        let relevant = try fixture.page(Q.words("lychee"))
        let newest = try fixture.page(Q.words("lychee"), sort: .newest)
        let oldest = try fixture.page(Q.words("lychee"), sort: .oldest)

        // Assert
        #expect(first.milliseconds == second.milliseconds)
        #expect(relevant.keys == [first, second])
        #expect(newest.keys == [first, second])
        #expect(oldest.keys == [first, second])
    }

    /// Newest pages of two through a group of five messages in one millisecond, between newer and older ones: every
    /// message once, the group in its stored order. Mistake caught: a page edge inside the group that skips or repeats
    /// a message, or a group read only in part.
    @Test func newestPagesThroughAMillisecondGroupOnce() throws {
        // Arrange
        let fixture = try ReaderFixture()
        let older = try fixture.add("budget older", daysAgo: 5)
        var group: [SearchDocKey] = []
        for index in 0..<5 {
            group.append(try fixture.add("budget group \(index)", daysAgo: 3))
        }
        let newer = try fixture.add("budget newer", daysAgo: 1)

        // Act
        let pages = try fixture.allPages(Q.words("budget"), sort: .newest, pageSize: 2)

        // Assert
        #expect(pages.flatMap(\.keys) == [newer] + group + [older])
    }
}

/// The cancel check between batches (P4; the lead's decision of 2026-11-17).
@Suite(.scratchDirectory)
struct CancelledSearchTests {
    /// A search given up before its page reads nothing; one given up after its walk's first batch reads no second
    /// batch; both end as `cancelled` with no partial page. Mistake caught: a walk that never asks, so a search typed
    /// past keeps costing to its end.
    @Test func aGivenUpSearchStopsBetweenBatches() throws {
        // Arrange
        let fixture = try ReaderFixture()
        try fixture.file.transaction {
            for index in 0..<300 {
                try fixture.add("budget \(index)", daysAgo: Double(index) * 0.01, room: ReaderFixture.daily)
            }
        }
        let query = try fixture.engine(Q.words("budget"))
        let store = FailingStore(file: fixture.file, failure: .busy, afterReads: 1_000)
        let asked = AskCounter()
        let atOnce = SearchFileReader(
            store: store, authority: StoreAgrees(), clock: StillClock(now: ReaderFixture.now), words: StandInAnalyzer(), cancelled: { true })
        let afterOne = SearchFileReader(
            store: store, authority: StoreAgrees(), clock: StillClock(now: ReaderFixture.now), words: StandInAnalyzer(),
            cancelled: { asked.next() > 2 })

        // Act
        let immediately = Result { () throws(SearchReaderFailure) in try atOnce.page(EngineRequest(query: query, cursor: nil, pageSize: 30), use: ReaderFixture.someUse) }
        let readsBefore = store.reads
        let afterFirstBatch = Result { () throws(SearchReaderFailure) in try afterOne.page(EngineRequest(query: query, cursor: nil, pageSize: 30), use: ReaderFixture.someUse) }

        // Assert
        #expect(throws: SearchReaderFailure.cancelled) { try immediately.get() }
        #expect(readsBefore == 0)
        #expect(throws: SearchReaderFailure.cancelled) { try afterFirstBatch.get() }
        #expect(store.reads == 1)
    }
}

/// Counts how often the reader asked whether it was given up.
final class AskCounter: Sendable {
    /// The count.
    private let count = Mutex(0)

    /// Counts one more question and returns the count.
    func next() -> Int {
        count.withLock { value in
            value += 1
            return value
        }
    }
}
