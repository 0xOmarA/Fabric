import FabricAppRole
import FabricCore
import FabricPresentation
import FabricRuntime
import FabricStrings
import Testing

/// Settings › Sync reads the history sync's own progress (`HistorySyncProgress`): every state, status and failure lands
/// on the page's words, and every conversation keeps its name, its count and its estimate.
@Suite
struct LeaseSyncPageSourceTests {
    /// A paused sync with one conversation of each status maps one to one, a repeated connection failure reads as
    /// Fabric not reaching the server, a disk failure as storage, an unknown estimate stays unknown, and a room without a
    /// stored name reads "Unnamed conversation", never its ID. Fails if a status, a pause or a failure lands on the wrong
    /// words.
    @Test func everyStatusAndFailureLandsOnThePage() throws {
        // Arrange
        let a = try RoomId("!a:example.org")
        let b = try RoomId("!b:example.org")
        let c = try RoomId("!c:example.org")
        let d = try RoomId("!d:example.org")
        let e = try RoomId("!e:example.org")
        let progress = HistorySyncProgress(
            state: .paused(.limitedConnection),
            conversations: [
                Self.conversation(a, .done, remaining: .none),
                Self.conversation(b, .inProgress(fractionDone: 0.4), remaining: .estimated(messages: 900)),
                Self.conversation(c, .notStarted, remaining: .unknown),
                Self.conversation(d, .failed(.repeatedlyFailed(.connectivity)), remaining: .unknown),
                Self.conversation(e, .failed(.repeatedlyFailed(.storageFull)), remaining: .unknown),
            ])

        // Act
        let overview = LeaseSyncPageSource.overview(of: progress, names: [a: "Announcements", b: "Design reviews", c: "Ava Chen", d: "Release planning"])
        let byRoom = Dictionary(uniqueKeysWithValues: overview.conversations.map { ($0.room, $0) })

        // Assert
        #expect(overview.activity == .paused(.limitedConnection))
        #expect(byRoom[a]?.state == .done && byRoom[a]?.estimatedRemaining == 0)
        #expect(byRoom[b]?.state == .inProgress(fraction: 0.4) && byRoom[b]?.estimatedRemaining == 900 && byRoom[b]?.name == "Design reviews")
        #expect(byRoom[c]?.state == .notStarted && byRoom[c]?.estimatedRemaining == nil)
        #expect(byRoom[d]?.state == .failed(.connection))
        #expect(byRoom[e]?.state == .failed(.storage) && byRoom[e]?.name == L10n.roomTitleUnnamed())
        #expect(LeaseSyncPageSource.activity(of: .retrying(after: .seconds(30))) == .waitingToRetry)
        #expect(LeaseSyncPageSource.activity(of: .off) == .off)
        #expect(LeaseSyncPageSource.state(of: .failed(.repeatedlyFailed(.serverTransient))) == .failed(.serverProblem))
        #expect(LeaseSyncPageSource.state(of: .failed(.serverGaveNothing)) == .failed(.serverGaveNothing))
    }

    /// A conversation of the sync with `status` and `remaining`, 120 messages on the device.
    static func conversation(_ room: RoomId, _ status: ConversationSyncStatus, remaining: HistoryRemaining) -> ConversationSyncProgress {
        ConversationSyncProgress(room: room, messagesOnDevice: 120, beginning: .notReached, coveredBack: nil, remaining: remaining, status: status)
    }
}
