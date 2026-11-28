import FabricAPI
import FabricCore
import FabricJSON
import FabricProtocol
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
/// `M_NOT_FOUND` dismisses the invitation locally and reads `invitation_gone`, as does an acceptance answered 403, also
/// once the sync has removed the invitation. A join that carries a first message (`MembershipCommand` version 2) queues
/// the message behind the join once the server accepted it, and its operation succeeds with the message's event, never
/// before the message was queued; a refused join sends nothing, a message confined to unencrypted rooms is withheld
/// from a room the store shows encrypted, and a message the policy holds needs the user, its park sheet opening the
/// send's intent, once the join's own intent is gone.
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
        let id = try await agent.submit(
            MembershipCommand(room: Self.invited, action: .leave, answersInvitation: true), lane: .serial(.room(Self.invited)), through: harness)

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
            MembershipCommand(room: Self.invited, action: .join(via: []), firstMessage: first, answersInvitation: true), lane: .serial(.room(Self.invited)),
            through: harness)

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

    /// The store shows the account joined before the agent's join with a first message had its own answer (the user's
    /// own Accept queued ahead of it, another device's, or a sync that came first): nothing names the message yet, so the
    /// operation reads running, never `succeeded` with no event; once the join's answer queued the message and its send
    /// went, it succeeds with the message's event.
    @Test func joinShownBeforeItsAnswerReadsRunningUntilItsMessageIsSent() async throws {
        // Arrange
        let harness = try await SendHarness.make(binding: .bound)
        let agent = try await AgentSide.open(harness)
        try await harness.invite(Self.invited, stripped: [Self.ownInvite])
        let first = FirstMessage(transaction: try TransactionId("joined-early"), send: .random(), content: SendHarness.content("hello bob"))
        let id = try await agent.submit(
            MembershipCommand(room: Self.invited, action: .join(via: []), firstMessage: first, answersInvitation: true), lane: .serial(.room(Self.invited)),
            through: harness)
        _ = try await harness.importer.importPending()

        // Act
        try await harness.join(Self.invited)
        let early = try await agent.status(of: id, MembershipCommand.kind)
        _ = try await harness.settle(IntentID(id))
        try await harness.settle()
        let finished = try await agent.status(of: id, MembershipCommand.kind)

        // Assert
        #expect(early == .found(.running(.unmeasured)))
        #expect(
            finished
                == .found(
                    .succeeded(
                        RegisteredSuccess(
                            kind: MembershipCommand.kind,
                            success: MembershipSuccess(room: Self.invited, person: SendHarness.me, membership: .join, event: try EventId("$joined-early"))))))
    }

    /// The policy holds a join's first message (its send parked `blockedByPolicy`, as the share step leaves it), as
    /// `message_person` accepting a pending invitation with a message meets it: the operation needs the user in Fabric,
    /// its park sheet opening the send's own intent, read through the join's kept payload once the engine deleted the
    /// join's success, and that send is the agent's operation among the live ones (the source of the attention notice
    /// and Settings' "Needs you"), never `running`. The join's own intent is observed and deleted in the engine pass that
    /// records it (the step writes the own membership its observation waits for), so this is the reading the agent
    /// meets. The send's first attempt is answered 502, so it waits on the clock for its retry while the park is
    /// written; nothing is sent after it.
    @Test func joinsFirstMessageHeldByThePolicyNeedsTheUser() async throws {
        // Arrange
        let harness = try await SendHarness.make(binding: .bound)
        let agent = try await AgentSide.open(harness)
        try await harness.invite(Self.invited, stripped: [Self.ownInvite])
        let first = FirstMessage(transaction: try TransactionId("joined-held"), send: .random(), content: SendHarness.content("hello bob"))
        harness.server.failTransiently(1)
        let id = try await agent.submit(
            MembershipCommand(room: Self.invited, action: .join(via: []), firstMessage: first, answersInvitation: true), lane: .serial(.room(Self.invited)),
            through: harness)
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
        try await harness.join(Self.invited)
        try await harness.settle()
        let join = try await harness.intent(IntentID(id))
        let held = try await agent.status(of: id, MembershipCommand.kind)
        let live = try await harness.read { snapshot throws(StoreFailure) in try kinds.agentOperations(in: snapshot) }

        // Assert
        let needs = KindStatus.needsUser(
            NeedsUserReason(
                wait: .forYouInFabric, sentence: "Fabric needs you to check who receives this.", destination: .parkedIntent(first.send),
                answer: .parkSheet(.blockedByPolicy)))
        #expect(join == .noRow)
        #expect(harness.server.puts.map(\.transaction) == [first.transaction])
        #expect(held == .found(needs))
        #expect(live.map(\.command) == [first.send])
        #expect(live.map(\.status) == [needs])
    }

    /// The agent accepts an invitation with a message confined to unencrypted rooms (its grant leaves encrypted
    /// conversations out) and the room turns out encrypted once joined: the join goes ahead, but the message's send ends
    /// before any request, its outgoing row and intent gone (nothing for the user to retry, nothing holding the lane), no
    /// `PUT /send` is made, and the operation ends `first_message_withheld`.
    @Test func confinedFirstMessageIsWithheldFromARoomThatTurnedOutEncrypted() async throws {
        // Arrange
        let harness = try await SendHarness.make(binding: .bound)
        let agent = try await AgentSide.open(harness)
        try await harness.invite(Self.invited, stripped: [Self.ownInvite])
        let first = FirstMessage(
            transaction: try TransactionId("withheld"), send: .random(), content: SendHarness.content("hello bob"), confinement: .unencryptedRooms)
        let id = try await agent.submit(
            MembershipCommand(room: Self.invited, action: .join(via: []), firstMessage: first, answersInvitation: true), lane: .serial(.room(Self.invited)),
            through: harness)
        _ = try await harness.importer.importPending()
        let encryption = try RoomEvents.state("m.room.encryption", "", #"{"algorithm":"m.megolm.v1.aes-sha2"}"#, id: "$encryption", in: Self.invited)
        try await harness.join(Self.invited, state: try UnreadFixture.baseState(of: Self.invited) + [encryption])

        // Act
        _ = try await harness.settle(IntentID(id))
        try await harness.settle()
        let queued = try await harness.outgoing(first.transaction)
        let send = try await harness.intent(IntentID(first.send))
        let status = try await agent.status(of: id, MembershipCommand.kind)

        // Assert
        #expect(queued == .noRow)
        #expect(send == .noRow)
        #expect(!harness.server.requests.contains { $0.contains("/send/") })
        #expect(status == .found(.failed(.registered(MembershipCommand.failureReasons[4]))))
    }

    /// The agent's acceptance of an invitation its sender withdrew is answered 403: the operation reads `invitation_gone`,
    /// and still does once the next sync delivered the leave and the account is no longer invited (the invitation's
    /// stripped state stays for the room's name, C-380), since the reading follows the command and the refusal, not the
    /// invitation.
    @Test func withdrawnInvitationStaysGoneOnceTheSyncRemovedIt() async throws {
        // Arrange
        let harness = try await SendHarness.make(binding: .bound)
        let agent = try await AgentSide.open(harness)
        try await harness.invite(Self.invited, stripped: [Self.ownInvite])
        harness.server.script("POST /_matrix/client/v3/join/\(Self.invited.rawValue)", first: [.refused(.forbidden, status: 403)])
        let id = try await agent.submit(
            MembershipCommand(room: Self.invited, action: .join(via: []), answersInvitation: true), lane: .serial(.room(Self.invited)), through: harness)
        _ = try await harness.importer.importPending()
        _ = try await harness.settle(IntentID(id))
        let refused = try await agent.status(of: id, MembershipCommand.kind)
        let left = try RoomEvents.state("m.room.member", SendHarness.me.rawValue, #"{"membership":"leave"}"#, id: "$withdrawn", in: Self.invited)
        let leave = try RoomEvents.delta(.leave, RoomEvents.after([left]), in: Self.invited)

        // Act
        try await harness.write { txn throws(StoreFailure) in
            try txn.isolated(.room(Self.invited)) { txn throws(StoreFailure) in
                _ = try RoomStateIngest(account: SendHarness.me).apply(leave, from: .stream(.incremental(.unobserved)), in: &txn)
            }
        }
        let held = try await harness.read { snapshot throws(StoreFailure) -> Bool in
            guard case .interned(let nid) = try snapshot.lookup(Self.invited) else {
                return false
            }
            guard case .known(let meta) = try RoomMetaStore.presence(of: nid, in: snapshot) else {
                return false
            }
            return meta.ownMembership == .invited
        }
        let later = try await agent.status(of: id, MembershipCommand.kind)

        // Assert
        #expect(refused == .found(.failed(.registered(MembershipCommand.failureReasons[3]))))
        #expect(!held)
        #expect(later == .found(.failed(.registered(MembershipCommand.failureReasons[3]))))
    }

    /// A version 2 join with a first message decodes into the value it encodes, and so does an accepted invitation's join
    /// whose message is confined to unencrypted rooms; a version 1 change still reads, with no message and answering no
    /// invitation; and a message on any change other than a join, or an invitation answered by a change other than a
    /// join or a leave, is refused.
    @Test func versionTwoJoinRoundTripsAndOnlyAJoinCarriesAMessage() throws {
        // Arrange
        let message = #""message":{"txn":"fabM","send":"0102030405060708090a0b0c0d0e0f10","content":{"msgtype":"m.text","body":"hi"}}"#
        let confinedMessage = #""message":{"txn":"fabM","send":"0102030405060708090a0b0c0d0e0f10","content":{"msgtype":"m.text","body":"hi"},"only":"unencrypted"}"#
        let join = #"{"room":"!r:x.test","action":{"action":"join","via":[]},"reason":null,\#(message)}"#
        let accept = #"{"room":"!r:x.test","action":{"action":"join","via":[]},"reason":null,\#(confinedMessage),"answers_invite":true}"#
        let released = #"{"room":"!r:x.test","action":{"action":"leave"},"reason":null}"#
        let leaveWithMessage = #"{"room":"!r:x.test","action":{"action":"leave"},"reason":null,\#(message)}"#
        let kickAnswering = #"{"room":"!r:x.test","action":{"action":"kick","user":"@b:x.test"},"reason":null,"answers_invite":true}"#

        // Act
        let decoded = try MembershipCommand(json: try JSONDocument.parse(Array(join.utf8)).root)
        let decodedAccept = try MembershipCommand(json: try JSONDocument.parse(Array(accept.utf8)).root)
        let decodedRelease = try MembershipCommand(json: try JSONDocument.parse(Array(released.utf8)).root)
        let refused = Result { try MembershipCommand(json: try JSONDocument.parse(Array(leaveWithMessage.utf8)).root) }
        let refusedKick = Result { try MembershipCommand(json: try JSONDocument.parse(Array(kickAnswering.utf8)).root) }

        // Assert
        #expect(decoded.firstMessage?.transaction == (try TransactionId("fabM")))
        #expect(decoded.firstMessage?.confinement == .anyRoom)
        #expect(!decoded.answersInvitation)
        #expect(decoded.jsonValue() == (try JSONDocument.parse(Array(join.utf8)).root.value()))
        #expect(decodedAccept.firstMessage?.confinement == .unencryptedRooms)
        #expect(decodedAccept.answersInvitation)
        #expect(decodedAccept.jsonValue() == (try JSONDocument.parse(Array(accept.utf8)).root.value()))
        #expect(decodedRelease.firstMessage == nil)
        #expect(!decodedRelease.answersInvitation)
        #expect(decodedRelease.jsonValue() == (try JSONDocument.parse(Array(released.utf8)).root.value()))
        #expect((try? refused.get()) == nil)
        #expect((try? refusedKick.get()) == nil)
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
