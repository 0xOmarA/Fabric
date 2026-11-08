import FabricAPI
import FabricCore
import FabricJSON
import FabricStore
@testable import FabricSync
import FabricTestScratchTesting
@testable import FabricWork
import Testing

/// The definitive failure of an agent's room command (agent access 6.3, 15.10, 15.11, 15.14; C54), driven through the
/// production importer, kinds and engine against the scripted server, and read the way the agent reads its operation.
/// An agent's refused state change or membership change leaves the room's serial lane in the failing transaction, so
/// the room's later sends go out, and its operation reads the kind's failure; the same change made by the user stays
/// failed at the head of the lane until the user retries or cancels it. An agent's decline the server answers
/// `M_NOT_FOUND` dismisses the invitation locally and reads `invitation_gone`. A join that carries a first message
/// (`MembershipCommand` version 2) queues the message behind the join once the server accepted it, and its operation
/// succeeds with the message's event; a refused join sends nothing.
@Suite(.scratchDirectory)
struct AgentRoomCommandFailureTests {
    /// The room of the harness.
    static let room = SendHarness.room
    /// The invited room.
    static let invited = try! RoomId("!invited:example.org")
    /// The server's 403.
    static let forbidden = try! ErrorCode("M_FORBIDDEN")

    /// A topic change the server refuses with 403, by its origin: the agent's is taken off the room's lane and reads
    /// `not_permitted`, and the user's message queued behind it goes out; the user's own stays failed and the message
    /// waits behind it, unsent.
    @Test(arguments: [FailingOrigin.agent, .user])
    func refusedStateChangeLeavesTheLaneOnlyForTheAgent(origin: FailingOrigin) async throws {
        // Arrange
        let harness = try await SendHarness.make(binding: .bound)
        let agent = try await AgentSide.open(harness)
        try await harness.join(Self.room)
        harness.server.script("PUT /_matrix/client/v3/rooms/\(Self.room.rawValue)/state/m.room.topic/", first: [.refused(.forbidden, status: 403)])
        let topic = SetStateCommand(room: Self.room, eventType: try EventType("m.room.topic"), stateKey: StateKey(""), content: ["topic": "new"])
        let id: CommandID
        switch origin {
        case .agent:
            id = try await agent.submit(topic, lane: .serial(.room(Self.room)), through: harness)
        case .user:
            let command = try Command(topic, lane: .serial(.room(Self.room)), origin: .ui)
            _ = try await harness.submitter.submit(command)
            id = command.id
        }
        _ = try await harness.importer.importPending()
        _ = try await harness.settle(IntentID(id))
        let message = try SendHarness.text("after the topic")

        // Act
        try await harness.submit(message)
        try await harness.settle()
        let row = try await harness.intent(IntentID(id))
        let status = try await agent.status(of: id, SetStateCommand.kind)
        let sent = harness.server.requests.contains { $0.hasPrefix("PUT ") && $0.contains("/send/m.room.message/\(message.transaction.rawValue)") }

        // Assert
        switch origin {
        case .agent:
            #expect(row == .noRow)
            #expect(status == .found(.failed(.registered(SetStateCommand.failureReasons[0]))))
            #expect(sent)
        case .user:
            guard case .found(let header) = row else {
                Issue.record("the user's refused change left the lane")
                return
            }
            #expect(header.state == .failed)
            #expect(!sent)
        }
    }

    /// The agent's join of a room it is banned from, refused with 403, leaves the room's lane and reads `not_permitted`.
    @Test func agentsRefusedJoinLeavesTheLaneAndReadsNotPermitted() async throws {
        // Arrange
        let harness = try await SendHarness.make(binding: .bound)
        let agent = try await AgentSide.open(harness)
        harness.server.script("POST /_matrix/client/v3/join/\(Self.invited.rawValue)", first: [.refused(.forbidden, status: 403)])
        let id = try await agent.submit(MembershipCommand(room: Self.invited, action: .join(via: [])), lane: .serial(.room(Self.invited)), through: harness)

        // Act
        _ = try await harness.importer.importPending()
        _ = try await harness.settle(IntentID(id))
        let row = try await harness.intent(IntentID(id))
        let status = try await agent.status(of: id, MembershipCommand.kind)

        // Assert
        #expect(row == .noRow)
        #expect(status == .found(.failed(.registered(MembershipCommand.failureReasons[0]))))
    }

    /// The agent's decline of a stored invitation the server answers `404 M_NOT_FOUND`, while the member event read back
    /// still states the invitation (so the refusal stands), dismisses the invitation (the room list's query reads it
    /// dismissed under its digest), leaves the lane and reads `invitation_gone`.
    @Test func agentsDeclineAnsweredNotFoundDismissesTheInvitation() async throws {
        // Arrange
        let harness = try await SendHarness.make(binding: .bound)
        let agent = try await AgentSide.open(harness)
        try await harness.invite(Self.invited, stripped: [Self.ownInvite])
        harness.server.script("POST /_matrix/client/v3/rooms/\(Self.invited.rawValue)/leave", first: [.refused(.notFound, status: 404)])
        harness.server.script(
            "GET /_matrix/client/v3/rooms/\(Self.invited.rawValue)/state/m.room.member/\(SendHarness.me.rawValue)", first: [.json(#"{"membership":"invite"}"#)])
        let before = try await harness.read { snapshot throws(StoreFailure) in try InviteDismissals.isDismissed(Self.invited, in: snapshot) }
        let id = try await agent.submit(MembershipCommand(room: Self.invited, action: .leave), lane: .serial(.room(Self.invited)), through: harness)

        // Act
        _ = try await harness.importer.importPending()
        _ = try await harness.settle(IntentID(id))
        let after = try await harness.read { snapshot throws(StoreFailure) in try InviteDismissals.isDismissed(Self.invited, in: snapshot) }
        let row = try await harness.intent(IntentID(id))
        let status = try await agent.status(of: id, MembershipCommand.kind)

        // Assert
        #expect(!before)
        #expect(after)
        #expect(row == .noRow)
        #expect(status == .found(.failed(.registered(MembershipCommand.failureReasons[3]))))
    }

    /// The agent's acceptance of an invitation with a first message: once the server accepted the join the message's
    /// send is queued in the room with the command's transaction and content and the operation reads running; once the
    /// room's state is known and the send goes, it reads `succeeded` with the join and the message's event.
    @Test func joinWithAFirstMessageQueuesItAndSucceedsWithItsEvent() async throws {
        // Arrange
        let harness = try await SendHarness.make(binding: .bound)
        let agent = try await AgentSide.open(harness)
        try await harness.invite(Self.invited, stripped: [Self.ownInvite])
        let first = FirstMessage(transaction: try TransactionId("joined-first"), send: .random(), content: SendHarness.content("hello bob"))
        let id = try await agent.submit(
            MembershipCommand(room: Self.invited, action: .join(via: []), firstMessage: first), lane: .serial(.room(Self.invited)), through: harness)

        // Act
        _ = try await harness.importer.importPending()
        _ = try await harness.settle(IntentID(id))
        let queued = try await harness.outgoing(first.transaction)
        let content = try await harness.content(first.transaction)
        try await harness.join(Self.invited)
        try await harness.settle()
        let finished = try await agent.status(of: id, MembershipCommand.kind)

        // Assert
        guard case .found(let row) = queued else {
            Issue.record("the first message was not queued with the join")
            return
        }
        #expect(row.room == Self.invited)
        #expect(content == first.content)
        #expect(
            finished
                == .found(
                    .succeeded(
                        RegisteredSuccess(
                            kind: MembershipCommand.kind,
                            success: MembershipSuccess(room: Self.invited, person: SendHarness.me, membership: .join, event: try EventId("$joined-first"))))))
    }

    /// A join with a first message the server refuses queues nothing: no outgoing row of the message, no send request;
    /// the refusal dismisses the invitation, so the operation reads `invitation_gone`.
    @Test func refusedJoinSendsNoFirstMessage() async throws {
        // Arrange
        let harness = try await SendHarness.make(binding: .bound)
        let agent = try await AgentSide.open(harness)
        try await harness.invite(Self.invited, stripped: [Self.ownInvite])
        harness.server.script("POST /_matrix/client/v3/join/\(Self.invited.rawValue)", first: [.refused(.forbidden, status: 403)])
        let first = FirstMessage(transaction: try TransactionId("never-sent"), send: .random(), content: SendHarness.content("hello bob"))
        let id = try await agent.submit(
            MembershipCommand(room: Self.invited, action: .join(via: []), firstMessage: first), lane: .serial(.room(Self.invited)), through: harness)

        // Act
        _ = try await harness.importer.importPending()
        _ = try await harness.settle(IntentID(id))
        try await harness.settle()
        let queued = try await harness.outgoing(first.transaction)
        let status = try await agent.status(of: id, MembershipCommand.kind)

        // Assert
        #expect(queued == .noRow)
        #expect(!harness.server.requests.contains { $0.contains("/send/") })
        #expect(status == .found(.failed(.registered(MembershipCommand.failureReasons[3]))))
    }

    /// A version 2 join with a first message decodes into the value it encodes; a version 1 change still reads, with no
    /// message; and a message on any change other than a join is refused.
    @Test func versionTwoJoinRoundTripsAndOnlyAJoinCarriesAMessage() throws {
        // Arrange
        let message = #""message":{"txn":"fabM","send":"0102030405060708090a0b0c0d0e0f10","content":{"msgtype":"m.text","body":"hi"}}"#
        let join = #"{"room":"!r:x.test","action":{"action":"join","via":[]},"reason":null,\#(message)}"#
        let released = #"{"room":"!r:x.test","action":{"action":"leave"},"reason":null}"#
        let leaveWithMessage = #"{"room":"!r:x.test","action":{"action":"leave"},"reason":null,\#(message)}"#

        // Act
        let decoded = try MembershipCommand(json: try JSONDocument.parse(Array(join.utf8)).root)
        let decodedRelease = try MembershipCommand(json: try JSONDocument.parse(Array(released.utf8)).root)
        let refused = Result { try MembershipCommand(json: try JSONDocument.parse(Array(leaveWithMessage.utf8)).root) }

        // Assert
        #expect(decoded.firstMessage?.transaction == (try TransactionId("fabM")))
        #expect(decoded.jsonValue() == (try JSONDocument.parse(Array(join.utf8)).root.value()))
        #expect(decodedRelease.firstMessage == nil)
        #expect(decodedRelease.jsonValue() == (try JSONDocument.parse(Array(released.utf8)).root.value()))
        #expect((try? refused.get()) == nil)
    }

    /// bob's invitation of the account, as the stripped state's own member event.
    static let ownInvite =
        #"{"type":"m.room.member","state_key":"@me:example.org","sender":"@bob:example.org","content":{"membership":"invite","is_direct":true}}"#
}

/// Who made the refused change.
enum FailingOrigin: String, Sendable, CustomTestStringConvertible {
    /// An agent-access client.
    case agent
    /// The user, in the window.
    case user

    /// The case's name.
    var testDescription: String { rawValue }
}
