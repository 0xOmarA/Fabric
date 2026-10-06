import FabricAPI
import FabricCore
import FabricJSON
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricWork
import Foundation
import Testing

/// Relations to items still in the queue (DC 12.2 "Relations to pending events"): the reaction waits for its
/// target's intent, names the target's event once it is known, and counts as the target's provisional
/// contribution until its own event is placed.
@Suite(.scratchDirectory)
struct PendingRelationTests {
    /// A reaction to a message still in the queue goes out after the message, its annotation naming the message's
    /// event, and the message's aggregate counts the reaction while it is outgoing.
    @Test func reactionToQueuedMessageNamesItsEventAndCountsMeanwhile() async throws {
        // Arrange
        let harness = try await SendHarness.make()
        let message = try SendHarness.text("react to me")
        let reaction = SendRoomEventCommand(
            room: SendHarness.room, transaction: .generate(), eventType: try EventType("m.reaction"),
            content: JSONObject(members: [JSONObject.Member(key: "m.relates_to", value: ["rel_type": "m.annotation", "key": "👍"])]),
            kind: .reaction, target: .pending(message.transaction))
        try await harness.submit(message)
        try await harness.submit(reaction)
        harness.server.hold(reaction.transaction)
        let event = try EventId("$\(message.transaction.rawValue)")

        // Act
        let counted = try await harness.withEngine { () async throws -> [ReactionGroup] in
            try await harness.until("the reaction's PUT waits") { harness.server.held == 1 }
            try await harness.sync([UnreadEvent.message(event.rawValue, from: SendHarness.me, body: "react to me")], edges: try UnreadEdges.first())
            let groups = try await harness.read { snapshot throws(StoreFailure) in try RelationsRead.reactions(on: event, in: snapshot) }
            harness.server.release()
            try await harness.until("the reaction is sent") { harness.server.puts.count == 2 && harness.server.held == 0 }
            return groups
        }
        let body = try JSONDocument.parse(try #require(harness.server.puts.last).body).root.value()

        // Assert
        #expect(harness.server.puts.map(\.transaction) == [message.transaction, reaction.transaction])
        #expect(body == ["m.relates_to": ["rel_type": "m.annotation", "key": "👍", "event_id": .string("$\(message.transaction.rawValue)")]])
        #expect(counted.map(\.count) == [1])
        #expect(counted.map(\.own) == [.outgoing(reaction.transaction)])
    }
}
