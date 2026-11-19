import FabricAPI
import FabricCore
import FabricE2EE
import FabricJSON
import FabricProtocol
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricWork
import Foundation
import Testing

/// Every send records the emoji it uses in `m.recent_emoji` (`recent_emoji.md`) once the server has taken it: the
/// transaction that records the event sent queues one `used` edit per emoji, in the order the uses happened, and logs
/// each in this Mac's own list (`OwnEmojiUses`); a send that never leaves counts nothing (DC 12.1, 13.3).
@Suite(.scratchDirectory)
struct RecentEmojiUseTests {
    /// The path of the account's document at the scripted server.
    static let document = ScriptedSendServer.accountDataPath(of: SendHarness.me, type: "m.recent_emoji")

    /// A reaction with an emoji key counts that emoji; a message counts each distinct emoji of its body in order of first
    /// appearance; a reaction keyed by text and an edit count nothing. Nothing counts before the sends leave; once the
    /// server took them, its document lists the last new emoji first, and this Mac's list holds the same uses, none of
    /// which stayed here (the room is unencrypted).
    @Test func reactionsAndMessagesCountTheirEmojiOnceTheServerTookThem() async throws {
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
        var intents: [IntentID] = []

        // Act
        intents.append(try await harness.submit(try Self.reaction("👍", to: target)))
        intents.append(try await harness.submit(try SendHarness.text("Party 🎉 at eight 👍🏽, bring 🎉")))
        intents.append(try await harness.submit(try Self.reaction("+1", to: target)))
        intents.append(try await harness.submit(edit))
        let key = SharedDocumentKey.globalAccountData(try EventType("m.recent_emoji"))
        let beforeSending = try await harness.read { snapshot throws(StoreFailure) in try SharedDocumentPending.edits(for: key, in: snapshot) }
        let run = try await harness.launch(watching: intents)
        try await run.settle()
        await run.stop()
        let own = try await harness.read { snapshot throws(StoreFailure) in try OwnEmojiUses.read(in: snapshot) }

        // Assert
        #expect(beforeSending.isEmpty)
        #expect(
            harness.server.document(at: Self.document).map { JSONValue.object($0) }
                == ["recent_emoji": [["emoji": "👍🏽", "total": 1], ["emoji": "🎉", "total": 1], ["emoji": "👍", "total": 1]]])
        #expect(own.map(\.emoji) == ["👍🏽", "🎉", "👍"])
        #expect(own.allSatisfy { !$0.lastStayed && $0.stayedTotal == 0 })
    }

    /// A message the server refuses never left: its emoji count nowhere, neither in the synced document nor on this Mac.
    @Test func aMessageTheServerRefusesCountsNothing() async throws {
        // Arrange
        let harness = try await SendHarness.make()
        harness.server.refuse(1, with: .forbidden, status: 403)

        // Act
        let intent = try await harness.submit(try SendHarness.text("a 🦊 for you"))
        let run = try await harness.launch(watching: [intent])
        try await run.settle()
        await run.stop()
        let own = try await harness.read { snapshot throws(StoreFailure) in try OwnEmojiUses.read(in: snapshot) }

        // Assert
        #expect(harness.server.document(at: Self.document) == nil)
        #expect(own.isEmpty)
    }

    /// The server's echo can remove a reaction's outgoing row before its held send answer arrives. The answer still
    /// counts the emoji once, locally and in the synced document.
    @Test func aReactionWhoseEchoComesFirstStillCountsOnce() async throws {
        // Arrange
        let harness = try await SendHarness.make()
        let send = try Self.reaction("🎉", to: EventId("$target:example.org"))
        let echo = UnreadEvent(
            id: try EventId("$\(send.transaction.rawValue)"), sender: SendHarness.me, type: send.eventType.rawValue, stateKey: nil,
            content: String(decoding: send.content.jsonValue().encoded(), as: UTF8.self),
            unsigned: #"{"transaction_id":"\#(send.transaction.rawValue)"}"#)
        harness.server.hold(send.transaction)
        let intent = try await harness.submit(send)

        // Act
        let run = try await harness.launch(watching: [intent])
        try #require(await harness.server.awaitHeld(1, settling: harness.time) == .reached)
        try await harness.sync([echo], edges: try UnreadEdges.first())
        let rowBeforeAnswer = try await harness.outgoing(send.transaction)
        harness.server.release()
        try await run.settle()
        let outcomes = run.outcomes
        await run.stop()
        let own = try await harness.read { snapshot throws(StoreFailure) in try OwnEmojiUses.read(in: snapshot) }

        // Assert
        #expect(rowBeforeAnswer == .noRow)
        #expect(outcomes == [.succeeded])
        #expect(own.map(\.emoji) == ["🎉"])
        #expect(harness.server.document(at: Self.document).map(JSONValue.object) == ["recent_emoji": [["emoji": "🎉", "total": 1]]])
    }

    /// Sends imported together can share a commit. The inbox position orders their uses even when the older reply
    /// arrives last, and a late private use of an emoji preserves its newer synced use.
    @Test func inboxOrderBreaksTiesBetweenSendsImportedTogether() async throws {
        // Arrange
        let harness = try await SendHarness.make()

        // Act
        try await harness.write { txn throws(StoreFailure) in
            try OwnEmojiUses.record(["👍", "🦊"], stayed: false, at: 42, sequence: 2, in: &txn)
            try OwnEmojiUses.record(["🎉", "🦊"], stayed: true, at: 42, sequence: 1, in: &txn)
        }
        let own = try await harness.read { snapshot throws(StoreFailure) in try OwnEmojiUses.read(in: snapshot) }

        // Assert
        #expect(own.map(\.emoji) == ["🦊", "👍", "🎉"])
        #expect(own.map(\.lastStayed) == [false, false, true])
        #expect(own.map(\.stayedTotal) == [1, 0, 1])
    }

    /// Which uses stay on this Mac: the text of a message into a room not known unencrypted (encrypted, or not known
    /// yet), never a reaction, wherever it is sent.
    @Test func onlyTextIntoARoomNotKnownUnencryptedStaysOnThisMac() throws {
        // Arrange
        let encrypted = RoomEncryptionFact.encrypted(
            RoomEncryptionParameters(algorithm: .megolmV1, period: .specDefault, messages: .specDefault), downgrade: .none)
        let plaintext = RoomEncryptionFact.unencrypted(confirmedBy: PlaintextConfirmation(evidence: .completeSnapshot, commit: try CommitSeq(1)))
        let facts: [RoomEncryptionFact] = [encrypted, .unknown, plaintext]

        // Act
        let messages = facts.map { RecentEmojiUse.staysOnThisMac(kind: .message, encryption: $0) }
        let reactions = facts.map { RecentEmojiUse.staysOnThisMac(kind: .reaction, encryption: $0) }

        // Assert
        #expect(messages == [true, true, false])
        #expect(reactions == [false, false, false])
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
