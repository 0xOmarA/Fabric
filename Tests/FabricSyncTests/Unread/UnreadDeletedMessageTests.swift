import FabricCore
import FabricProtocol
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Testing

/// A message whose deletion the Mac holds never counts toward unread or toward mentions (DC 11.2; the owner's report
/// of counts that reading does not clear): whether the deletion came in the batch that brought the message, before it
/// in that batch, or in a later sync, and whether the message is in the conversation or a reply in a thread the account
/// follows. Only Alice's other message counts: in the room's total in the conversation, and in its thread alone in a
/// followed thread, whose plain replies count in no total (R18, Slack's rule).
@Suite(.scratchDirectory)
struct UnreadDeletedMessageTests {
    /// The room.
    static let room = try! RoomId("!deleted-counts:example.org")
    /// The account's own message, the root of the thread it follows.
    static let root = try! EventId("$mine")

    /// When the deletion reached the Mac.
    enum Arrival: String, CaseIterable, Sendable, CustomTestStringConvertible {
        /// In the batch that brought the message, after it.
        case sameBatchAfter
        /// In the batch that brought the message, before it.
        case sameBatchBefore
        /// In the next sync.
        case laterSync

        var testDescription: String { rawValue }
    }

    /// Where the deleted message is.
    enum Place: String, CaseIterable, Sendable, CustomTestStringConvertible {
        /// In the conversation.
        case conversation
        /// A reply in the thread of the account's own message, which it follows.
        case followedThread

        var testDescription: String { rawValue }
    }

    /// Alice's message mentioning the account, in `place`.
    static func mention(_ id: String, in place: Place) -> UnreadEvent {
        let thread =
            switch place {
            case .conversation: ""
            case .followedThread: #","m.relates_to":{"rel_type":"m.thread","event_id":"\#(root.rawValue)"}"#
            }
        return UnreadEvent(
            id: try! EventId(id), sender: UnreadFixture.alice, type: "m.room.message", stateKey: nil,
            content: #"{"msgtype":"m.text","body":"look here","m.mentions":{"user_ids":["@me:example.org"]}\#(thread)}"#)
    }

    /// Alice's message that counts, in `place`.
    static func counted(in place: Place) -> UnreadEvent {
        switch place {
        case .conversation: .message("$counted")
        case .followedThread: .threadReply("$counted", root: root)
        }
    }

    /// Alice's deletion of `$deleted`.
    static let deletion = UnreadEvent(
        id: try! EventId("$deletion"), sender: UnreadFixture.alice, type: "m.room.redaction", stateKey: nil, content: #"{"redacts":"$deleted"}"#)

    /// Alice's mention of the account, deleted as `arrival` says, counts neither as unread nor as a mention.
    @Test(arguments: Arrival.allCases, Place.allCases)
    func aDeletedMessageNeverCounts(_ arrival: Arrival, _ place: Place) async throws {
        // Arrange
        let fixture = try await UnreadFixture.make()
        try await fixture.join(Self.room)
        let start: [UnreadEvent] = [.message(Self.root.rawValue, from: UnreadFixture.me), Self.counted(in: place)]
        let deleted = Self.mention("$deleted", in: place)

        // Act
        switch arrival {
        case .sameBatchAfter:
            try await fixture.settledSync(Self.room, start + [deleted, Self.deletion], edges: try UnreadEdges.first())
        case .sameBatchBefore:
            try await fixture.settledSync(Self.room, start + [Self.deletion, deleted], edges: try UnreadEdges.first())
        case .laterSync:
            try await fixture.settledSync(Self.room, start + [deleted], edges: try UnreadEdges.first())
            try await fixture.settledSync(Self.room, [Self.deletion], edges: try UnreadEdges.next(since: 1, limit: 20))
        }
        guard case .counted(let counts) = try await fixture.counts(Self.room) else {
            throw UnreadFixtureError.notCounted
        }

        // Assert
        switch place {
        case .conversation:
            #expect(counts.total.unread == .exact(1))
        case .followedThread:
            #expect(counts.total.unread == .exact(0))
            #expect(counts.threads.values.map(\.unread) == [.exact(1)], "\(counts.threads)")
        }
        #expect(counts.total.highlight == .exact(0))
        #expect(try await fixture.auditMatches(Self.room))
    }
}
