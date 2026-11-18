import FabricAPI
import FabricAccount
import FabricAppRole
import FabricCore
import FabricJSON
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricUI
import FabricWork
import Testing

/// The recent-emoji document through the production send path (`recent_emoji.md`, DC 13.3): a reaction sent from the
/// window queues one `m.recent_emoji` use once the server has taken it, and the owner writes the document with the emoji
/// first while another client's entries stay exactly as written, a total spelled `19.0` (the schema's `total` is a
/// number) and an emoji no picker knows included. Weaker oracle: the homeserver's answers are scripted as a
/// spec-following server sends them.
///
/// No wait has a clock or a time limit: the test waits for the document's write on the wire (`firstWrite(under:)`).
@MainActor
@Suite(.serialized, .scratchDirectory)
struct RecentEmojiCompositionTests {
    /// The account-data path of the recent emoji, as the wire sees it.
    nonisolated static let emojiPath = "/_matrix/client/v3/user/@me:fabric.test/account_data/m.recent_emoji"
    /// The room the reaction goes to.
    nonisolated static let room = try! RoomId("!room0:fabric.test")

    /// A 👍 reaction sent from the window writes `m.recent_emoji` with 👍 first at a total of 1, followed by 🎉 at
    /// `19.0` and another client's unknown entry, both with their exact number text (JSON numbers compare by text).
    @Test func aReactionWritesTheEmojiFirstKeepingAnotherClientsEntriesExactly() async throws {
        // Arrange
        let before = #"{"recent_emoji":[{"emoji":"🎉","total":19.0},{"emoji":"org.example.parrot","total":3,"org.example.note":"kept"}]}"#
        let after = #"{"recent_emoji":[{"emoji":"👍","total":1},{"emoji":"🎉","total":19.0},{"emoji":"org.example.parrot","total":3,"org.example.note":"kept"}]}"#
        let open = try await OpenWindow.launch(rooms: 1, messages: 1) { scene, _ in
            scene.transport.answer(.get, "/_matrix/client/v3/sync", status: 200, body: #"{"next_batch":"s1"}"#)
            scene.transport.answer(.put, pathPrefix: "/_matrix/client/v3/rooms/!room0:fabric.test/send/m.reaction/", status: 200, body: #"{"event_id":"$reaction:fabric.test"}"#)
            scene.transport.answer(.get, Self.emojiPath, status: 200, body: before)
            scene.transport.answer(.put, Self.emojiPath, status: 200, body: "{}")
            scene.transport.answer(.get, Self.emojiPath, status: 200, body: after, onceStarted: .put, Self.emojiPath)
        }
        await open.waitUntilOwned()
        let target = try EventId("$m0-0:fabric.test")
        let relation: JSONValue = ["rel_type": "m.annotation", "event_id": .string(target.rawValue), "key": "👍"]
        let reaction = SendRoomEventCommand(
            room: Self.room, transaction: .generate(), eventType: try EventType("m.reaction"),
            content: JSONObject(members: [JSONObject.Member(key: "m.relates_to", value: relation)]), kind: .reaction, target: .event(target))

        // Act
        _ = try await open.session.surface.sends.submit(reaction, origin: .ui)
        let write = await open.scene.transport.firstWrite(under: Self.emojiPath)
        let written: JSONValue? = try write.map { try JSONDocument.parse($0.seen.body).root.value() }
        await open.close()

        // Assert
        #expect(write?.method == .put)
        #expect(written == (try JSONDocument.parse(Array(after.utf8)).root.value()))
    }
}
