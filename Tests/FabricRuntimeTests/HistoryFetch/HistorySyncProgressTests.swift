import FabricCore
import FabricRuntime
import FabricSearch
import Testing

/// One conversation's line on the sync's progress page (`ConversationFacts.progress(of:)`): done, in progress with the
/// share of its lifetime covered and an estimate of what is left, not started, or failed.
struct HistorySyncProgressTests {
    /// A day in milliseconds.
    static let day: Int64 = 86_400_000
    /// The room every case reads.
    static func room() throws -> RoomId {
        try RoomId("!progress:example.org")
    }

    /// A room created on day 0, last active on day 1,000, fetched back to day 500 with 100 messages stored, is half done,
    /// with about 100 messages left. Fails if the share were not the covered part of its lifetime, or the estimate did
    /// not carry the stored messages' rate back to the creation.
    @Test func aHalfFetchedRoomIsHalfDoneWithItsRateCarriedBack() throws {
        // Arrange
        let facts = ConversationFacts(
            messages: 100, searched: .back(to: ServerInstant(milliseconds: 500 * Self.day)), newestGap: .open, created: 0, latest: 1_000 * Self.day)

        // Act
        let progress = facts.progress(of: try Self.room())

        // Assert
        #expect(progress.status == .inProgress(fractionDone: 0.5))
        #expect(progress.remaining == .estimated(messages: 100))
        #expect(progress.beginning == .notReached)
        #expect(progress.messagesOnDevice == 100)
    }

    /// Only what sign-in brought is "not started" with nothing known left; a page in flight makes it "in progress".
    /// Fails if a fresh room counted as started, or an in-flight one as not.
    @Test func onlySignInsMessagesIsNotStartedUntilAPageIsInFlight() throws {
        // Arrange
        let back = ServerInstant(milliseconds: 999 * Self.day)
        let idle = ConversationFacts(messages: 20, searched: .notDownloaded(back: back), newestGap: .open, created: 0, latest: 1_000 * Self.day)
        let paging = ConversationFacts(
            messages: 20, searched: .notDownloaded(back: back), newestGap: .open, created: 0, latest: 1_000 * Self.day, inFlight: true)

        // Act
        let idleProgress = idle.progress(of: try Self.room())
        let pagingProgress = paging.progress(of: try Self.room())

        // Assert
        #expect(idleProgress.status == .notStarted)
        #expect(idleProgress.remaining == .unknown)
        #expect(pagingProgress.status == .inProgress(fractionDone: 0.001))
    }

    /// The beginning reached, or a newest gap eviction left, is done with nothing left; an `unavailable` gap or six
    /// failures in a row is failed with its reason. Fails if any of them were reported as another status.
    @Test func doneAndFailedConversations() throws {
        // Arrange
        let back = ServerInstant(milliseconds: 10 * Self.day)
        let reached = ConversationFacts(messages: 40, searched: .all(.roomStart), newestGap: .none, created: 0, latest: Self.day)
        let evicted = ConversationFacts(messages: 5_000, searched: .back(to: back), newestGap: .evicted, created: 0, latest: 20 * Self.day)
        let unavailable = ConversationFacts(messages: 50, searched: .back(to: back), newestGap: .unavailable, created: 0, latest: 20 * Self.day)
        let failing = ConversationFacts(
            messages: 50, searched: .back(to: back), newestGap: .open, created: 0, latest: 20 * Self.day, failed: .repeatedlyFailed(.serverTransient))

        // Act
        let statuses = try [reached, evicted, unavailable, failing].map { try $0.progress(of: Self.room()) }

        // Assert
        #expect(statuses.map(\.status) == [.done, .done, .failed(.serverGaveNothing), .failed(.repeatedlyFailed(.serverTransient))])
        #expect(statuses[0].beginning == .reached(.roomStart))
        #expect(statuses[0].remaining == HistoryRemaining.none)
        #expect(statuses[1].remaining == HistoryRemaining.none)
    }

    /// The overall share is the mean of the conversations' shares, and the counts add up per status. Fails if a done
    /// conversation did not count fully or a failed one counted.
    @Test func theOverallShareIsTheMeanOfTheConversations() throws {
        // Arrange
        let lines: [ConversationSyncStatus] = [.done, .inProgress(fractionDone: 0.5), .notStarted, .failed(.refused)]
        let conversations = try lines.enumerated().map { index, status in
            ConversationSyncProgress(
                room: try RoomId("!r\(index):example.org"), messagesOnDevice: 0, beginning: .notReached, coveredBack: nil, remaining: .unknown,
                status: status)
        }

        // Act
        let progress = HistorySyncProgress(state: .running, conversations: conversations)

        // Assert
        #expect(progress.fractionDone == 0.375)
        #expect(progress.counts.done == 1 && progress.counts.inProgress == 1 && progress.counts.notStarted == 1 && progress.counts.failed == 1)
    }

    @Test func completedRoomHistoryReportsItsRemainingThreads() throws {
        // Arrange
        let facts = ConversationFacts(messages: 250, searched: .all(.roomStart), newestGap: .none, created: 0, latest: Self.day, threadsPending: 3)

        // Act
        let progress = facts.progress(of: try Self.room())

        // Assert
        #expect(progress.status == .syncingThreads(remaining: 3))
        #expect(progress.beginning == .reached(.roomStart))
        #expect(progress.remaining == .unknown)
    }
}
