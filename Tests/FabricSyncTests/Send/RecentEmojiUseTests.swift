import FabricCore
import FabricJSON
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricWork
import Foundation
import Testing

/// Every send records the emoji it uses in `m.recent_emoji` (`recent_emoji.md`): importing a send queues one
/// `used` edit per emoji, in the order the uses happened, beside the send itself (DC 12.1, 13.3).
@Suite(.scratchDirectory)
struct RecentEmojiUseTests {
    /// A reaction with an emoji key queues that emoji; a message queues each distinct emoji of its body in order of
    /// first appearance; a reaction keyed by text and an edit queue nothing.
    @Test func reactionsAndMessagesQueueTheirEmojiAsRecentEmojiUses() async throws {
        // Arrange
        let harness = try await SendHarness.make()
        let target = try EventId("$target:example.org")
        let edit = SendRoomEventCommand(
            room: SendHarness.room, transaction: .generate(), eventType: try EventType("m.room.message"),
            content: JSONObject(members: [
                JSONObject.Member(key: "msgtype", value: "m.text"), JSONObject.Member(key: "body", value: "* 🚀"),
                JSONObject.Member(key: "m.new_content", value: ["msgtype": "m.text", "body": "🚀"]),
                JSONObject.Member(key: "m.relates_to", value: ["rel_type": "m.replace", "event_id": .string(target.rawValue)]),
            ]), kind: .edit, target: .event(target))

        // Act
        try await harness.submit(try Self.reaction("👍", to: target))
        try await harness.submit(try SendHarness.text("Party 🎉 at eight 👍🏽, bring 🎉"))
        try await harness.submit(try Self.reaction("+1", to: target))
        try await harness.submit(edit)
        let document = SharedDocumentKey.globalAccountData(try EventType("m.recent_emoji"))
        let queued = try await harness.read { snapshot throws(StoreFailure) in try SharedDocumentPending.edits(for: document, in: snapshot) }

        // Assert
        #expect(queued == [.recentEmoji(.used(try RecentEmoji("👍"))), .recentEmoji(.used(try RecentEmoji("🎉"))), .recentEmoji(.used(try RecentEmoji("👍🏽")))])
    }

    /// A reaction to `target` keyed exactly `key`, as a command that bypasses `RoomActions` carries it (the reaction
    /// actions qualify the key first, which `SendQueueCompositionTests` checks).
    static func reaction(_ key: String, to target: EventId) throws -> SendRoomEventCommand {
        let relation: JSONValue = ["rel_type": "m.annotation", "event_id": .string(target.rawValue), "key": .string(key)]
        return SendRoomEventCommand(
            room: SendHarness.room, transaction: .generate(), eventType: try EventType("m.reaction"),
            content: JSONObject(members: [JSONObject.Member(key: "m.relates_to", value: relation)]), kind: .reaction, target: .event(target))
    }
}
