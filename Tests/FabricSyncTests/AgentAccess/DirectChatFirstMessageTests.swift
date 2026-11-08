import FabricCore
import FabricJSON
import FabricStore
@testable import FabricSync
import FabricTestScratchTesting
@testable import FabricWork
import Testing

/// `OpenDMCommand` version 2 (agent access 15.8): a direct chat created with its first message. The creation queues the
/// message's send in the transaction that records the room, before the join is observed, so the message is in the store
/// from then on; the send leaves once the chat exists; and the agent reads the operation `succeeded` with the room and
/// the message's event only once that send has its event. A version 1 payload reads unchanged.
@Suite(.scratchDirectory)
struct DirectChatFirstMessageTests {
    /// The person the chat is with.
    static let carol = try! UserId("@carol:example.org")
    /// The chat the server creates.
    static let chat = try! RoomId("!first:example.org")

    /// After the creation's request the message's outgoing row is in the store, in the new chat, with the command's
    /// transaction and content, and the operation reads running; once the join is observed and the send goes, it reads
    /// `succeeded` with the chat and the event the server gave that transaction.
    @Test func firstMessageIsQueuedWithTheRoomAndTheOperationSucceedsWithItsEvent() async throws {
        // Arrange
        let harness = try await SendHarness.make(binding: .bound)
        let agent = try await AgentSide.open(harness)
        harness.server.createRooms(as: Self.chat)
        let first = FirstMessage(transaction: try TransactionId("first"), content: SendHarness.content("hello carol"))
        let id = try await agent.submit(OpenDMCommand(user: Self.carol, firstMessage: first), lane: .independent, through: harness)

        // Act
        _ = try await harness.importer.importPending()
        _ = try await harness.settle(IntentID(id))
        let queued = try await harness.outgoing(first.transaction)
        let content = try await harness.content(first.transaction)
        let creating = try await agent.status(of: id, OpenDMCommand.kind)
        try await harness.join(Self.chat)
        try await harness.settle()
        let finished = try await agent.status(of: id, OpenDMCommand.kind)

        // Assert
        guard case .found(let row) = queued else {
            Issue.record("the first message was not queued with the room")
            return
        }
        #expect(row.room == Self.chat)
        #expect(content == first.content)
        #expect(creating == .found(.running(.unmeasured)))
        #expect(
            finished
                == .found(.succeeded(RegisteredSuccess(kind: OpenDMCommand.kind, success: DirectChatSuccess(room: Self.chat, event: try EventId("$first"))))))
    }

    /// A version 2 command and creation payload with a first message decode into the values they encode, and the
    /// released version 1 forms (no message) still read, with none.
    @Test func versionTwoPayloadsRoundTripAndVersionOneReadsWithoutAMessage() throws {
        // Arrange
        let command = #"{"user":"@b:x.test","message":{"txn":"fabM","content":{"msgtype":"m.text","body":"hi"}}}"#
        let creation =
            #"{"request":{"invite":["@b:x.test"],"creation_content":{"app.fabric.idempotency_key":"k"}},"key":"k","purpose":{"direct":"@b:x.test"},"message":{"txn":"fabM","content":{"msgtype":"m.text","body":"hi"}},"room":null}"#
        let released = #"{"user":"@b:x.test"}"#

        // Act
        let decodedCommand = try OpenDMCommand(json: try JSONDocument.parse(Array(command.utf8)).root)
        let decodedCreation = try RoomCreationPayload(json: try JSONDocument.parse(Array(creation.utf8)).root)
        let decodedRelease = try OpenDMCommand(json: try JSONDocument.parse(Array(released.utf8)).root)

        // Assert
        #expect(decodedCommand.firstMessage?.transaction == (try TransactionId("fabM")))
        #expect(decodedCommand.jsonValue() == (try JSONDocument.parse(Array(command.utf8)).root.value()))
        #expect(decodedCreation.firstMessage == decodedCommand.firstMessage)
        #expect(decodedCreation.jsonValue() == (try JSONDocument.parse(Array(creation.utf8)).root.value()))
        #expect(decodedRelease.firstMessage == nil)
        #expect(decodedRelease.jsonValue() == ["user": "@b:x.test"])
    }
}
