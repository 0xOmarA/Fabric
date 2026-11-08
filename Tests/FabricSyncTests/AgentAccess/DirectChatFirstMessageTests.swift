import FabricAPI
import FabricCore
import FabricJSON
import FabricStore
@testable import FabricSync
import FabricTestScratch
import FabricTestScratchTesting
import FabricTestTime
@testable import FabricWork
import Testing

/// `OpenDMCommand` version 2 (agent access 15.8): a direct chat created with its first message. The creation queues the
/// message's send, under the send ID the command chose and with the creation's agent origin, before the join is
/// observed, so the message is in the store from then on; the send leaves once the chat exists; and the agent reads the
/// operation `succeeded` with the room and the message's event only once that send has its event. Until then it reads
/// the send's own state: running while it sends (never the reader's fault branch), needing the user while the policy
/// holds it, the send then being the agent's own operation; a message that failed, or that the user cancelled or
/// dismissed, ends it `first_message_not_sent` for good. A kill after the server made the room and before its record
/// leaves one room and one message. A version 1 payload reads unchanged.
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
        let first = try Self.message()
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
        let command = #"{"user":"@b:x.test","message":{"txn":"fabM","send":"0102030405060708090a0b0c0d0e0f10","content":{"msgtype":"m.text","body":"hi"}}}"#
        let creation =
            #"{"request":{"invite":["@b:x.test"],"creation_content":{"app.fabric.idempotency_key":"k"}},"key":"k","purpose":{"direct":"@b:x.test"},"message":{"txn":"fabM","send":"0102030405060708090a0b0c0d0e0f10","content":{"msgtype":"m.text","body":"hi"}},"room":null}"#
        let released = #"{"user":"@b:x.test"}"#

        // Act
        let decodedCommand = try OpenDMCommand(json: try JSONDocument.parse(Array(command.utf8)).root)
        let decodedCreation = try RoomCreationPayload(json: try JSONDocument.parse(Array(creation.utf8)).root)
        let decodedRelease = try OpenDMCommand(json: try JSONDocument.parse(Array(released.utf8)).root)

        // Assert
        #expect(decodedCommand.firstMessage?.transaction == (try TransactionId("fabM")))
        #expect(decodedCommand.firstMessage?.send == (try CommandID(bytes: Array(1...16))))
        #expect(decodedCommand.jsonValue() == (try JSONDocument.parse(Array(command.utf8)).root.value()))
        #expect(decodedCreation.firstMessage == decodedCommand.firstMessage)
        #expect(decodedCreation.jsonValue() == (try JSONDocument.parse(Array(creation.utf8)).root.value()))
        #expect(decodedRelease.firstMessage == nil)
        #expect(decodedRelease.jsonValue() == ["user": "@b:x.test"])
    }

    /// The first message's `PUT` is held: the chat exists (the creation's intent succeeded) and the message is on its
    /// way, and the kind's own reading says so, `running`, instead of leaving the reader with a succeeded intent and no
    /// success value; once the server accepts it the operation succeeds with its event.
    @Test func firstMessageOnItsWayKeepsTheCreatedChatsOperationRunning() async throws {
        // Arrange
        let harness = try await SendHarness.make(binding: .bound)
        let agent = try await AgentSide.open(harness)
        harness.server.createRooms(as: Self.chat)
        let first = try Self.message()
        let id = try await agent.submit(OpenDMCommand(user: Self.carol, firstMessage: first), lane: .independent, through: harness)
        _ = try await harness.importer.importPending()
        _ = try await harness.settle(IntentID(id))
        try await harness.join(Self.chat)
        harness.server.hold(first.transaction)

        // Act
        let run = try await harness.launch()
        try #require(await harness.server.awaitHeld(1, settling: harness.time) == .reached)
        let reading = try await harness.read { snapshot throws(StoreFailure) -> String in
            guard case .found(let header) = try IntentRecords.header(of: IntentID(id), in: snapshot), header.state == .succeeded else {
                return "the creation has not succeeded"
            }
            return Self.describe(try OpenDMCommand.reading(of: header, in: snapshot))
        }
        let sending = try await agent.status(of: id, OpenDMCommand.kind)
        harness.server.release()
        try await run.settle()
        await run.stop()
        let sent = try await agent.status(of: id, OpenDMCommand.kind)

        // Assert
        #expect(reading == "running")
        #expect(sending == .found(.running(.unmeasured)))
        #expect(sent == .found(.succeeded(RegisteredSuccess(kind: OpenDMCommand.kind, success: DirectChatSuccess(room: Self.chat, event: try EventId("$first"))))))
    }

    /// The user cancels the queued first message before the chat is joined: nothing is sent, and the operation ends
    /// `first_message_not_sent`, also when read again later, never `running` for ever.
    @Test func firstMessageCancelledBeforeItLeavesEndsTheOperationNotSent() async throws {
        // Arrange
        let harness = try await SendHarness.make(binding: .bound)
        let agent = try await AgentSide.open(harness)
        harness.server.createRooms(as: Self.chat)
        let first = try Self.message()
        let id = try await agent.submit(OpenDMCommand(user: Self.carol, firstMessage: first), lane: .independent, through: harness)
        _ = try await harness.importer.importPending()
        _ = try await harness.settle(IntentID(id))

        // Act
        try await harness.submit(CancelOutgoingCommand(room: Self.chat, item: first.transaction), lane: .serial(.room(Self.chat)))
        try await harness.join(Self.chat)
        try await harness.settle()
        let ended = try await agent.status(of: id, OpenDMCommand.kind)
        try await harness.settle()
        let later = try await agent.status(of: id, OpenDMCommand.kind)

        // Assert
        #expect(harness.server.puts.isEmpty)
        #expect(ended == .found(.failed(.registered(OpenDMCommand.failureReasons[1]))))
        #expect(later == ended)
    }

    /// The server refuses the first message for good: the operation ends `first_message_not_sent`, not `succeeded`, and
    /// stays so once the user dismisses the failed message, whose row and intent are then gone.
    @Test func firstMessageThatFailedReadsNotSentAndStaysSoOnceDismissed() async throws {
        // Arrange
        let harness = try await SendHarness.make(binding: .bound)
        let agent = try await AgentSide.open(harness)
        harness.server.createRooms(as: Self.chat)
        harness.server.refuse(1, with: .forbidden, status: 403)
        let first = try Self.message()
        let id = try await agent.submit(OpenDMCommand(user: Self.carol, firstMessage: first), lane: .independent, through: harness)
        _ = try await harness.importer.importPending()
        _ = try await harness.settle(IntentID(id))
        try await harness.join(Self.chat)

        // Act
        try await harness.settle()
        let failed = try await agent.status(of: id, OpenDMCommand.kind)
        try await harness.submit(CancelOutgoingCommand(room: Self.chat, item: first.transaction), lane: .serial(.room(Self.chat)))
        try await harness.settle()
        let row = try await harness.outgoing(first.transaction)
        let dismissed = try await agent.status(of: id, OpenDMCommand.kind)

        // Assert
        #expect(failed == .found(.failed(.registered(OpenDMCommand.failureReasons[1]))))
        guard case .noRow = row else {
            Issue.record("the dismissed message's row is still there: \(row)")
            return
        }
        #expect(dismissed == failed)
    }

    /// The policy holds the first message (its send parked `blockedByPolicy`, as the share step leaves it): the operation
    /// needs the user in Fabric, its park sheet opening the send's own intent, and that send is the agent's operation
    /// among the live ones (the source of the attention notice and Settings' "Needs you"), while the creation itself is
    /// done.
    @Test func firstMessageHeldByThePolicyNeedsTheUserAndIsTheAgentsOperation() async throws {
        // Arrange
        let harness = try await SendHarness.make(binding: .bound)
        let agent = try await AgentSide.open(harness)
        harness.server.createRooms(as: Self.chat)
        let first = try Self.message()
        let id = try await agent.submit(OpenDMCommand(user: Self.carol, firstMessage: first), lane: .independent, through: harness)
        _ = try await harness.importer.importPending()
        _ = try await harness.settle(IntentID(id))
        let kinds = try RegisteredKinds(RoomKindRegistrations.all)

        // Act
        try await harness.write { txn throws(StoreFailure) in
            guard case .found(let header) = try IntentRecords.header(of: IntentID(first.send), in: txn),
                case .found(let record) = try OutgoingRows.record(of: first.transaction, in: txn)
            else {
                throw .constraint(ConstraintName(kind: .storeInvariant, detail: "the first message was not queued"))
            }
            try OutgoingRows.setPhase(.blocked(.trustPolicy), of: record, in: &txn)
            try IntentWrites.park(header, reason: .blockedByPolicy, in: &txn)
        }
        try await harness.join(Self.chat)
        try await harness.settle()
        let held = try await agent.status(of: id, OpenDMCommand.kind)
        let live = try await harness.read { snapshot throws(StoreFailure) in try kinds.agentOperations(in: snapshot) }

        // Assert
        let needs = KindStatus.needsUser(
            NeedsUserReason(
                wait: .forYouInFabric, sentence: "Fabric needs you to check who receives this.", destination: .parkedIntent(first.send),
                answer: .parkSheet(.blockedByPolicy)))
        #expect(harness.server.puts.isEmpty)
        #expect(held == .found(needs))
        #expect(live.map(\.command) == [first.send])
        #expect(live.map(\.status) == [needs])
        #expect(live.map(\.origin.client) == [try ClientKey(bytes: Array(repeating: 2, count: 16))])
    }

    /// The owner is killed after the server created the chat and before the creation's record committed: the next owner
    /// reads the chat back by its idempotency key instead of creating a second one, queues the first message once, and
    /// the server receives that message once; the operation succeeds with its event.
    @Test func openDMWithFirstMessageSurvivesKillBetweenCreateAndSend() async throws {
        // Arrange
        let harness = try await SendHarness.make(binding: .bound)
        let agent = try await AgentSide.open(harness)
        harness.server.createRooms(as: Self.chat)
        let first = try Self.message()
        let id = try await agent.submit(OpenDMCommand(user: Self.carol, firstMessage: first), lane: .independent, through: harness)
        _ = try await harness.importer.importPending()
        let rule = CrashScopeRule(name: "room.afterCreateBeforeRecord", match: .occurrence(1), action: .fail)

        // Act
        let killed = await CrashPoints.withRules([rule], world: try TestScratch.newFolder(named: "world")) { _ in
            await harness.runEngineUntilItStops(on: ManualTimeSource().timeSource)
        }
        let queuedAtTheKill = try await harness.outgoing(first.transaction)
        let key = try await harness.read { snapshot throws(StoreFailure) -> String? in
            guard case .found(let payload) = try IntentRecords.payload(of: IntentID(id), as: OpenDMKind.self, in: snapshot) else {
                return nil
            }
            return payload.key
        }
        let created = try #require(key)
        let createType = try EventType("m.room.create")
        let createState = ScriptedSendServer.path(of: GetRoomStateWithKey(roomId: Self.chat, eventType: createType, stateKey: StateKey(""), format: nil))
        harness.server.script("GET " + ScriptedSendServer.path(of: GetJoinedRooms()), first: [.json(#"{"joined_rooms":["\#(Self.chat.rawValue)"]}"#)])
        harness.server.script("GET " + createState, first: [.json(#"{"creator":"@me:example.org","app.fabric.idempotency_key":"\#(created)"}"#)])
        _ = try await harness.settle(IntentID(id))
        try await harness.join(Self.chat)
        try await harness.settle()
        let finished = try await agent.status(of: id, OpenDMCommand.kind)

        // Assert
        #expect((try? killed.get()) == nil)
        guard case .noRow = queuedAtTheKill else {
            Issue.record("the first message was queued before the chat's record: \(queuedAtTheKill)")
            return
        }
        #expect(harness.server.roomCreations == 1)
        #expect(harness.server.puts.map(\.transaction) == [first.transaction])
        #expect(
            finished
                == .found(.succeeded(RegisteredSuccess(kind: OpenDMCommand.kind, success: DirectChatSuccess(room: Self.chat, event: try EventId("$first"))))))
    }

    /// The first message every case sends: transaction `first`, so the scripted server gives it the event `$first`.
    static func message() throws -> FirstMessage {
        FirstMessage(transaction: try TransactionId("first"), send: .random(), content: SendHarness.content("hello carol"))
    }

    /// The case name of a kind's reading, for an assertion.
    static func describe(_ reading: KindReading<DirectChatSuccess>) -> String {
        switch reading {
        case .followIntent: "followIntent"
        case .running: "running"
        case .waiting: "waiting"
        case .needsUser: "needsUser"
        case .succeeded: "succeeded"
        case .failed: "failed"
        }
    }
}
