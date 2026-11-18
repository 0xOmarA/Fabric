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

    /// A state event of `type` with `stateKey` and `content` from `sender`.
    static func state(_ id: String, _ type: String, key: String, content: String, from sender: UserId = UnreadFixture.alice) -> UnreadEvent {
        UnreadEvent(id: try! EventId(id), sender: sender, type: type, stateKey: key, content: content)
    }

    /// One line of each kind of activity line from Alice and Bob after Alice's message, which counts, and her message
    /// that she then deletes, which counts no more: the count is the one message.
    @Test func noKindOfActivityLineCounts() async throws {
        // Arrange
        let fixture = try await UnreadFixture.make()
        try await fixture.join(Self.room)
        let bob = UnreadFixture.bob.rawValue
        let lines: [UnreadEvent] = [
            .message("$deleted"),
            .message("$counted"),
            Self.state("$join", "m.room.member", key: bob, content: #"{"membership":"join","displayname":"Bob"}"#, from: UnreadFixture.bob),
            Self.state("$rename", "m.room.member", key: bob, content: #"{"membership":"join","displayname":"Bobby"}"#, from: UnreadFixture.bob),
            Self.state("$kick", "m.room.member", key: bob, content: #"{"membership":"leave","reason":"spam"}"#),
            Self.state("$invite3p", "m.room.third_party_invite", key: "token", content: #"{"display_name":"carol@example.org"}"#),
            Self.state("$name", "m.room.name", key: "", content: #"{"name":"Renamed"}"#),
            Self.state("$pins", "m.room.pinned_events", key: "", content: #"{"pinned":["$counted"]}"#),
            Self.state("$policy", "m.policy.rule.user", key: "rule", content: #"{"entity":"@spam:example.org","reason":"spam","recommendation":"m.ban"}"#),
            UnreadEvent(id: try EventId("$unknown"), sender: UnreadFixture.alice, type: "org.example.custom", stateKey: nil, content: #"{"body":"something new"}"#),
            UnreadEvent(id: try EventId("$redaction"), sender: UnreadFixture.alice, type: "m.room.redaction", stateKey: nil, content: #"{"redacts":"$deleted"}"#),
        ]

        // Act
        try await fixture.sync(Self.room, lines, edges: try UnreadEdges.first())
        let counts = try await fixture.mainCounts(Self.room)

        // Assert
        #expect(counts.unread == .exact(1))
        #expect(try await fixture.auditMatches(Self.room))
    }
}
