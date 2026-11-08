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
    /// event; while its own `PUT` is held in flight, the message's aggregate counts it once as this device's outgoing
    /// reaction. Both intents succeed, and the reaction's emoji is recorded once in `m.recent_emoji`.
    @Test func reactionHeldInFlightCountsAsOutgoingAndNamesTheSentMessage() async throws {
        // Arrange
        let harness = try await SendHarness.make()
        let message = try SendHarness.text("react to me")
        let reaction = SendRoomEventCommand(
            room: SendHarness.room, transaction: .generate(), eventType: try EventType("m.reaction"),
            content: JSONObject(members: [JSONObject.Member(key: "m.relates_to", value: ["rel_type": "m.annotation", "key": "👍"])]),
            kind: .reaction, target: .pending(message.transaction))
        let messageIntent = try await harness.submit(message)
        let reactionIntent = try await harness.submit(reaction)
        harness.server.hold(reaction.transaction)
        let event = try EventId("$\(message.transaction.rawValue)")
        let recentEmoji = ScriptedSendServer.accountDataPath(of: SendHarness.me, type: "m.recent_emoji")

        // Act
        let run = try await harness.launch(watching: [messageIntent, reactionIntent])
        try #require(await harness.server.awaitHeld(1, settling: harness.time) == .reached)
        try await harness.sync([UnreadEvent.message(event.rawValue, from: SendHarness.me, body: "react to me")], edges: try UnreadEdges.first())
        let counted = try await harness.read { snapshot throws(StoreFailure) in try RelationsRead.reactions(on: event, in: snapshot) }
        harness.server.release()
        try await run.settle()
        let outcomes = run.outcomes
        await run.stop()
        let intents = try await harness.intents()
        let body = try JSONDocument.parse(try #require(harness.server.puts.last).body).root.value()

        // Assert
        #expect(counted.map(\.count) == [1])
        #expect(counted.map(\.own) == [.outgoing(reaction.transaction)])
        #expect(outcomes == [.succeeded, .succeeded])
        #expect(harness.server.puts.map(\.transaction) == [message.transaction, reaction.transaction])
        #expect(body == ["m.relates_to": ["rel_type": "m.annotation", "key": "👍", "event_id": .string(event.rawValue)]])
        #expect(harness.server.requests.filter { $0.hasPrefix("PUT ") && $0.hasSuffix(recentEmoji) }.count == 1)
        #expect(harness.server.document(at: recentEmoji).map { JSONValue.object($0) } == ["recent_emoji": [["emoji": "👍", "total": 1]]])
        #expect(intents.isEmpty)
    }
}
