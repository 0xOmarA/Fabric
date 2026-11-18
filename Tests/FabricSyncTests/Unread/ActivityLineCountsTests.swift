import FabricCore
import FabricProtocol
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Testing

/// Activity lines never leave a conversation unread (DESIGN 3.8.8.7: a hidden line counts nowhere): every kind a person
/// can hide (joins and leaves, name and picture changes, removals and bans, conversation changes, pins, deleted
/// messages, events this app cannot show) is a line that the unread count never counts, so hiding one cannot leave an
/// unread count with nothing to read behind it.
@Suite(.scratchDirectory)
struct ActivityLineCountsTests {
    /// The room.
    static let room = try! RoomId("!activity-counts:example.org")

    /// One kind of activity line, as the events that make it after Alice's message `$counted`.
    struct Line: Sendable, CustomTestStringConvertible {
        /// What it is.
        let says: String
        /// Its events.
        let events: [UnreadEvent]

        var testDescription: String { says }
    }

    /// A state event of `type` with `stateKey` and `content` from `sender`.
    static func state(_ id: String, _ type: String, key: String, content: String, from sender: UserId = UnreadFixture.alice) -> UnreadEvent {
        UnreadEvent(id: try! EventId(id), sender: sender, type: type, stateKey: key, content: content)
    }

    /// Bob's member event with `content`, sent by `sender`.
    static func bob(_ id: String, _ content: String, from sender: UserId = UnreadFixture.bob) -> UnreadEvent {
        state(id, "m.room.member", key: UnreadFixture.bob.rawValue, content: content, from: sender)
    }

    /// One line of each kind of activity line.
    static let lines: [Line] = [
        Line(says: "Bob joined", events: [bob("$join", #"{"membership":"join","displayname":"Bob"}"#)]),
        Line(says: "Bob renamed himself", events: [bob("$rename", #"{"membership":"join","displayname":"Bobby"}"#)]),
        Line(says: "Alice removed Bob", events: [bob("$kick", #"{"membership":"leave","reason":"spam"}"#, from: UnreadFixture.alice)]),
        Line(says: "Alice invited by email", events: [state("$invite3p", "m.room.third_party_invite", key: "token", content: #"{"display_name":"carol@example.org"}"#)]),
        Line(says: "Alice renamed the conversation", events: [state("$name", "m.room.name", key: "", content: #"{"name":"Renamed"}"#)]),
        Line(says: "Alice pinned a message", events: [state("$pins", "m.room.pinned_events", key: "", content: #"{"pinned":["$counted"]}"#)]),
        Line(
            says: "a policy rule", events: [state("$policy", "m.policy.rule.user", key: "rule", content: #"{"entity":"@spam:example.org","reason":"spam","recommendation":"m.ban"}"#)]),
        Line(
            says: "an event this app cannot show",
            events: [UnreadEvent(id: try! EventId("$unknown"), sender: UnreadFixture.alice, type: "org.example.custom", stateKey: nil, content: #"{"body":"something new"}"#)]),
        Line(
            says: "Alice deleted her message",
            events: [
                .message("$deleted"),
                UnreadEvent(id: try! EventId("$redaction"), sender: UnreadFixture.alice, type: "m.room.redaction", stateKey: nil, content: #"{"redacts":"$deleted"}"#),
            ]),
    ]

    /// After Alice's message, which counts, the line counts nothing: the count stays one.
    @Test(arguments: lines)
    func noKindOfActivityLineCounts(_ line: Line) async throws {
        // Arrange
        let fixture = try await UnreadFixture.make()
        try await fixture.join(Self.room)

        // Act
        try await fixture.sync(Self.room, [.message("$counted")] + line.events, edges: try UnreadEdges.first())
        let counts = try await fixture.mainCounts(Self.room)

        // Assert
        #expect(counts.unread == .exact(1))
        #expect(try await fixture.auditMatches(Self.room))
    }

    /// Alice's message deleted in a later sync than the one that brought it counts no more: the count is her other one.
    @Test func aMessageDeletedInALaterSyncCountsNoMore() async throws {
        // Arrange
        let fixture = try await UnreadFixture.make()
        try await fixture.join(Self.room)
        try await fixture.sync(Self.room, [.message("$counted"), .message("$deleted")], edges: try UnreadEdges.first())
        let before = try await fixture.mainCounts(Self.room)

        // Act
        try await fixture.sync(
            Self.room,
            [UnreadEvent(id: try EventId("$redaction"), sender: UnreadFixture.alice, type: "m.room.redaction", stateKey: nil, content: #"{"redacts":"$deleted"}"#)],
            edges: try UnreadEdges.next(since: 2, limit: 20))
        let counts = try await fixture.mainCounts(Self.room)

        // Assert
        #expect(before.unread == .exact(2))
        #expect(counts.unread == .exact(1))
        #expect(try await fixture.auditMatches(Self.room))
    }
}
