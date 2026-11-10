import FabricCore
import FabricPresentation
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Foundation
import Testing

/// The room-list preview of a latest event DC's summary leaves to presentation (DC 10.3: a membership change or a
/// call, previewed as nothing): the row says it as its transcript row does, so a conversation with no message yet still
/// has its preview line, as every row of Slack's DMs list has (DESIGN.md 3.4.4).
@MainActor
@Suite(.scratchDirectory)
struct LatestEventPreviewTests {
    /// A room whose latest event invites Bob.
    static let invited = try! RoomId("!invited:example.org")
    /// A room whose latest event is Alice's video call.
    static let video = try! RoomId("!video:example.org")
    /// A room whose latest event is Alice's voice call.
    static let voice = try! RoomId("!voice:example.org")
    /// A room whose latest event is a message.
    static let plain = try! RoomId("!plain:example.org")

    /// Alice inviting Bob reads "Bob was invited" in the list, her call invites "Alice started a video call" or "Alice
    /// started a call" by the offer's media, and a message keeps its text.
    @Test func membershipChangesAndCallsAreDescribedInTheRoomList() async throws {
        // Arrange
        let store = try await PresentationStore.composed()
        for (room, name) in [(Self.invited, "Invited"), (Self.video, "Video"), (Self.voice, "Voice"), (Self.plain, "Plain")] {
            try await store.join(room, name: name, members: [PresentationStore.alice, PresentationStore.bob])
        }

        // Act
        try await store.sync([
            TestMessage.state(
                "$invite", type: "m.room.member", key: PresentationStore.bob.rawValue, in: Self.invited, content: #"{"membership":"invite","displayname":"Bob"}"#,
                at: 1_700_000_050_000),
            Self.callInvite("$video", in: Self.video, sdp: #"v=0\r\nm=audio 9 UDP/TLS/RTP/SAVPF 111\r\nm=video 9 UDP/TLS/RTP/SAVPF 96\r\n"#),
            Self.callInvite("$voice", in: Self.voice, sdp: #"v=0\r\nm=audio 9 UDP/TLS/RTP/SAVPF 111\r\n"#),
            TestMessage("$text", in: Self.plain, body: "plain words", at: 1_700_000_050_000),
        ])
        let previews = try await UnverifiedDevicePreviewTests.previews(of: store)
        await store.release()

        // Assert
        #expect(previews[Self.invited] == .event(.invited(.named(UserText("Bob")))))
        #expect(previews[Self.video] == .event(.callStarted(.named(UserText("Alice")), video: true)))
        #expect(previews[Self.voice] == .event(.callStarted(.named(UserText("Alice")), video: false)))
        #expect(previews[Self.plain] == .text(UserText("plain words")))
    }

    /// Alice's `m.call.invite` in `room` offering `sdp` (JSON-escaped).
    static func callInvite(_ id: String, in room: RoomId, sdp: String) -> TestMessage {
        TestMessage(
            id, in: room, from: PresentationStore.alice, type: "m.call.invite", extra: "",
            content: #"{"call_id":"call-\#(id.dropFirst())","party_id":"alice-party","version":"1","lifetime":60000,"offer":{"type":"offer","sdp":"\#(sdp)"}}"#,
            at: 1_700_000_050_000)
    }
}
