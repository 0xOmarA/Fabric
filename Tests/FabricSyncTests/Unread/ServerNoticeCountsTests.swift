import FabricCore
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Testing

/// Server notices and the unread counts (DC 9.9, 11.2; spec `server_notices.md`): an `m.server_notice` message
/// counts only in the room tagged `m.server_notice`; anywhere else clients must ignore it, so it never leaves the
/// room unread, and writing the room's `m.tag` counts the room again.
@Suite(.scratchDirectory)
struct ServerNoticeCountsTests {
    /// The room every test uses.
    static let room = try! RoomId("!notices:example.org")

    /// A text message and a server notice from Alice in a room without the tag: only the text message counts,
    /// and the stored rows equal a rebuild.
    @Test func serverNoticeOutsideTheNoticeRoomDoesNotCount() async throws {
        // Arrange
        let fixture = try await UnreadFixture.make()
        try await fixture.join(Self.room)

        // Act
        try await fixture.sync(Self.room, [.message("$m1"), Self.serverNotice("$n1")], edges: try UnreadEdges.first())
        let counts = try await fixture.mainCounts(Self.room)

        // Assert
        #expect(counts.unread == .exact(1))
        #expect(counts.notify == .exact(1))
        #expect(try await fixture.auditMatches(Self.room))
    }

    /// Tagging the room `m.server_notice` after the notice arrived counts the notice; removing the tag stops
    /// counting it again; each write leaves rows equal to a rebuild.
    @Test func writingTheTagCountsTheRoomsServerNoticesAgain() async throws {
        // Arrange
        let fixture = try await UnreadFixture.make()
        try await fixture.join(Self.room)
        try await fixture.sync(Self.room, [.message("$m1"), Self.serverNotice("$n1")], edges: try UnreadEdges.first())

        // Act
        try await fixture.setRoomAccountData(Self.room, type: "m.tag", content: #"{"tags":{"m.server_notice":{}}}"#)
        let tagged = try await fixture.mainCounts(Self.room)
        let taggedAudit = try await fixture.auditMatches(Self.room)
        try await fixture.setRoomAccountData(Self.room, type: "m.tag", content: #"{"tags":{"u.work":{}}}"#)
        let untagged = try await fixture.mainCounts(Self.room)
        let untaggedAudit = try await fixture.auditMatches(Self.room)

        // Assert
        #expect(tagged.unread == .exact(2))
        #expect(tagged.notify == .exact(2))
        #expect(taggedAudit)
        #expect(untagged.unread == .exact(1))
        #expect(untagged.notify == .exact(1))
        #expect(untaggedAudit)
    }

    /// An `m.server_notice` message from Alice.
    static func serverNotice(_ id: String) -> UnreadEvent {
        UnreadEvent(
            id: try! EventId(id), sender: UnreadFixture.alice, type: "m.room.message", stateKey: nil,
            content: #"{"msgtype":"m.server_notice","body":"Usage limit reached","server_notice_type":"m.server_notice.usage_limit_reached"}"#)
    }
}
