import FabricCore
import FabricPresentation
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Foundation
import Testing

/// A window resolves the room aliases its messages link to from the store's canonical-alias state, so an alias pill of a
/// room this Mac knows can read its name; an alias two rooms publish, or none, stays unresolved.
@MainActor
@Suite(.scratchDirectory)
struct MentionedRoomsTests {
    /// The room the message is in.
    nonisolated static let room = try! RoomId("!links:example.org")
    /// The room publishing `#lobby:example.org`.
    nonisolated static let lobby = try! RoomId("!lobby:example.org")

    /// The message links `#lobby` by a percent-encoded matrix.to link, `#twice` (published by two rooms) by a
    /// `matrix:r/` link, and `#nobody`; only `#lobby` resolves, to its one room.
    @Test func theWindowResolvesAnAliasExactlyOneStoredRoomPublishes() async throws {
        // Arrange
        let store = try await PresentationStore.make()
        let other = try RoomId("!other:example.org")
        try await store.join(Self.room, name: "Links", members: [PresentationStore.alice])
        try await store.join(Self.lobby, name: "Lobby", members: [PresentationStore.alice], state: [Hoisted.aliases("lobby", Hoisted.lobbyAliases)])
        try await store.join(other, name: "Other", members: [PresentationStore.alice], state: [Hoisted.aliases("other", Hoisted.otherAliases)])
        try await store.sync([TestMessage("$m1", in: Self.room, from: PresentationStore.alice, content: Hoisted.message, at: 1_700_000_100_000)])
        let frames = TestFrames()

        // Act
        let timeline = TimelineModel(context: store.timelineContext(frames: frames, events: RecordingFetches()), room: Self.room, thread: .main)
        await frames.run { timeline.statistics.applications == 1 }
        let rooms = timeline.content.mentionedRooms
        await store.release()

        // Assert
        #expect(rooms == [try RoomAlias("#lobby:example.org"): Self.lobby], "\(rooms)")
    }
}

/// The contents of this file's test, whose links hold `//`, kept outside the test body.
private enum Hoisted {
    /// The lobby publishes `#lobby` and `#twice`.
    static let lobbyAliases = ##"{"alias":"#lobby:example.org","alt_aliases":["#twice:example.org"]}"##
    /// The other room publishes `#twice` too.
    static let otherAliases = ##"{"alias":"#twice:example.org"}"##
    /// A canonical-alias state event with `content`.
    static func aliases(_ local: String, _ content: String) -> String {
        ##"{"event_id":"$\##(local)-alias","type":"m.room.canonical_alias","state_key":"","sender":"@alice:example.org","origin_server_ts":1700000000000,"content":\##(content)}"##
    }
    /// The message linking the three aliases.
    static let message = ##"""
        {"msgtype":"m.text","body":"lobby, twice, nobody","format":"org.matrix.custom.html",\##
        "formatted_body":"<a href=\"https://matrix.to/#/%23lobby%3Aexample.org\">#lobby</a>, <a href=\"matrix:r/twice:example.org\">#twice</a>, <a href=\"https://matrix.to/#/#nobody:example.org\">#nobody</a>"}
        """##
}
