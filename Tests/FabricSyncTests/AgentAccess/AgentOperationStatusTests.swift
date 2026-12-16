import FabricAPI
import FabricCore
import FabricJSON
import FabricProtocol
import FabricStore
@testable import FabricSync
import FabricTestScratchTesting
import FabricTestStore
import FabricTestTime
import Foundation
@testable import FabricWork
import Testing

/// Agent-access operation status over DC's room kinds, read the way the agent reads it while the app owns the account
/// (agent access 6.3, CR-W12-93): a reader pool and an inbox handle of the agent's own, over committed data only.
///
/// The engine deletes intent rows that did not succeed too (a cancel, the user's dismissal of a failure, an own
/// membership change superseding the room's failed ones), so a command's terminal outcome must survive its row: these
/// tests read the status after each such deletion, through the production handlers that delete.
@Suite(.scratchDirectory)
struct AgentOperationStatusTests {
    /// The person the membership changes target.
    static let carol = try! UserId("@carol:example.org")
    /// The server's 403.
    static let forbidden = try! ErrorCode("M_FORBIDDEN")
    /// The send kind's `not_permitted`.
    static let sendRefused = KindFailure.registered(SendRoomEventCommand.failureReasons[0])
    /// The membership kind's `not_permitted`.
    static let membershipRefused = KindFailure.registered(MembershipCommand.failureReasons[0])
    /// The direct chat the server creates.
    static let directChat = try! RoomId("!dm:example.org")

    /// An agent's send cancelled with `sync.cancelOutgoing` while still queued reads `cancelled`: the cancel deleted its
    /// intent and outgoing row, and the end kept beside its payload says how it ended.
    @Test func agentSendCancelledWhileQueuedReadsCancelled() async throws {
        // Arrange
        let harness = try await SendHarness.make(binding: .bound)
        let agent = try await AgentSide.open(harness)
        let send = try SendHarness.text("cancel me")
        let id = try await agent.submitSend(send, through: harness)
        _ = try await harness.importer.importPending()
        let before = try await agent.status(of: id, SendRoomEventCommand.kind)

        // Act
        try await harness.submit(CancelOutgoingCommand(room: SendHarness.room, item: send.transaction))
        let after = try await agent.status(of: id, SendRoomEventCommand.kind)

        // Assert
        #expect(before == .found(.waiting(.forOwner)))
        #expect(try await harness.intent(IntentID(id)) == .noRow)
        #expect(after == .found(.cancelled))
    }

    /// An agent's send the server refused with 403 reads the kind's `not_permitted`; the user then dismisses it (the
    /// failed item's cancel deletes its intent and row) and it still reads `not_permitted`, never `unknown` or a success.
    @Test func dismissedFailedAgentSendKeepsItsFailure() async throws {
        // Arrange
        let harness = try await SendHarness.make(binding: .bound)
        let agent = try await AgentSide.open(harness)
        harness.server.refuse(1, with: .forbidden, status: 403)
        let send = try SendHarness.text("refused")
        let id = try await agent.submitSend(send, through: harness)
        _ = try await harness.importer.importPending()
        _ = try await harness.settle(IntentID(id))
        let failed = try await agent.status(of: id, SendRoomEventCommand.kind)

        // Act
        try await harness.submit(CancelOutgoingCommand(room: SendHarness.room, item: send.transaction))
        let dismissed = try await agent.status(of: id, SendRoomEventCommand.kind)

        // Assert
        #expect(failed == .found(.failed(Self.sendRefused)))
        #expect(try await harness.intent(IntentID(id)) == .noRow)
        #expect(dismissed == .found(.failed(Self.sendRefused)))
    }

    /// An agent's invite that failed with 403 is superseded when the user's own leave of the room is imported (the
    /// membership handler cancels the room's failed membership changes); it still reads `not_permitted`, not the
    /// invite's success.
    @Test func supersededFailedAgentInviteKeepsItsFailure() async throws {
        // Arrange
        let harness = try await SendHarness.make(binding: .bound)
        let agent = try await AgentSide.open(harness)
        let invite = try await agent.submit(MembershipCommand(room: SendHarness.room, action: .invite(Self.carol)), lane: .serial(.room(SendHarness.room)), through: harness)
        _ = try await harness.importer.importPending()
        try await agent.fail(invite, .rejected(Self.forbidden), harness: harness)
        let failed = try await agent.status(of: invite, MembershipCommand.kind)

        // Act
        try await harness.submit(MembershipCommand(room: SendHarness.room, action: .leave))
        let superseded = try await agent.status(of: invite, MembershipCommand.kind)

        // Assert
        #expect(failed == .found(.failed(Self.membershipRefused)))
        #expect(try await harness.intent(IntentID(invite)) == .noRow)
        #expect(superseded == .found(.failed(Self.membershipRefused)))
    }

    /// The agent reads each registered room kind's status while the app owns the account: queued in the inbox, running
    /// or waiting once imported, its success once committed data shows it, and each failure the kind registers or the
    /// shared reason, through the agent's own reader pool and inbox handle.
    @Test(arguments: NonOwnerCase.allCases)
    func operationStatusIsReadableFromANonOwner(_ row: NonOwnerCase) async throws {
        // Arrange
        let harness = try await SendHarness.make(binding: .bound)
        let agent = try await AgentSide.open(harness)

        // Act
        let statuses = try await row.drive(harness, agent)

        // Assert
        #expect(statuses == row.expected)
    }

    /// Every registered value reads back its preview from its intent once imported (none for a kind that makes no
    /// intent), reads running or waiting until its success condition holds, and then its kind's success, encoded as AA
    /// 6.3 says (each compared with a literal JSON object): every `MembershipCommand` value once its intent succeeded
    /// (an own join at once, the room row already showing it), naming the user or the target and the membership it
    /// leads to; a state change once the room's state holds the event the server returned; a message and an attachment
    /// once sent; a new direct chat once created and joined; a history fill once its intent succeeded; a cancel of a
    /// queued send once imported (the import cancelled it), and a withdrawal once imported.
    @Test(arguments: RegisteredValue.allCases)
    func everyRegisteredValueHasStatusSuccessAndPreview(_ value: RegisteredValue) async throws {
        // Arrange
        let harness = try await SendHarness.make(binding: .bound)
        let agent = try await AgentSide.open(harness)
        let id = try await value.submit(harness, agent)
        _ = try await harness.importer.importPending()
        let kinds = try RegisteredKinds(RoomKindRegistrations.all)
        let preview = try await harness.read { snapshot throws(StoreFailure) in try kinds.preview(of: id, in: snapshot) }
        let before = try await agent.status(of: id, value.kind)

        // Act
        try await value.complete(id, harness, agent)
        let after = try await agent.status(of: id, value.kind)

        // Assert
        #expect(preview == value.preview)
        #expect(before == value.before)
        #expect(after == .found(.succeeded(value.success)))
        #expect(value.success.value == value.successJSON)
    }

    /// A membership change that targets another person succeeds only once the store shows that person's membership the
    /// change leads to (invite: `invite`; kick and unban: `leave`; ban: `ban`), and its success names that person and
    /// that membership (compared with a literal JSON object); before, and with another membership stored, it is still
    /// running.
    @Test(arguments: TargetedCase.allCases)
    func targetedMembershipSucceedsOnceTheTargetHoldsItsMembership(_ row: TargetedCase) async throws {
        // Arrange
        let harness = try await SendHarness.make(binding: .bound)
        let agent = try await AgentSide.open(harness)
        let command = MembershipCommand(room: SendHarness.room, action: row.action)
        let id = try await agent.submit(command, lane: .serial(.room(SendHarness.room)), through: harness)
        _ = try await harness.importer.importPending()
        try await harness.join(SendHarness.room, state: try UnreadFixture.baseState(of: SendHarness.room) + [try Self.member(Self.carol, row.other)])
        let other = try await agent.status(of: id, MembershipCommand.kind)

        // Act
        try await harness.join(SendHarness.room, state: try UnreadFixture.baseState(of: SendHarness.room) + [try Self.member(Self.carol, row.leadsTo)])
        let held = try await agent.status(of: id, MembershipCommand.kind)

        // Assert
        #expect(other == .found(.running(.unmeasured)))
        #expect(held == .found(.succeeded(RegisteredSuccess(kind: MembershipCommand.kind, success: LiteralSuccess(row.success)))))
    }

    /// An agent's attachment send reads its upload's progress while the outgoing row is uploading: `running` with the
    /// bytes done of the total, not an unmeasured run.
    @Test func attachmentSendReadsItsUploadProgress() async throws {
        // Arrange
        let harness = try await SendHarness.make(binding: .bound)
        let agent = try await AgentSide.open(harness)
        let send = try SendHarness.text("attachment")
        let id = try await agent.submitSend(send, through: harness)
        _ = try await harness.importer.importPending()

        // Act
        try await harness.write { txn throws(StoreFailure) in
            guard case .found(let record) = try OutgoingRows.record(of: send.transaction, in: txn) else {
                throw .constraint(ConstraintName(kind: .storeInvariant, detail: "no outgoing row"))
            }
            try OutgoingRows.setPhase(.uploading(done: 4_096, total: 10_000), of: record, in: &txn)
        }
        let status = try await agent.status(of: id, SendRoomEventCommand.kind)

        // Assert
        #expect(status == .found(.running(.measured(done: 4_096, total: 10_000))))
    }

    /// An agent's read marker for a member reads running while its publishing intent (which takes the command's ID)
    /// waits, and succeeded once the server took it; one whose publication the server refuses reads that failure.
    @Test(arguments: [MarkerOutcome.published, .refused])
    func markReadSucceedsOnceItsMarkerIsSent(_ outcome: MarkerOutcome) async throws {
        // Arrange
        let room = try RoomId("!markers:example.org")
        let harness = try await MarkerHarness.make(room: room)
        try await harness.fixture.sync(room, [.message("$m1"), .message("$m2")], edges: try UnreadEdges.first())
        let agent = try await AgentSide.open(harness.fixture.schema)
        let mark = MarkReadCommand(
            room: room, event: try EventId("$m2"), thread: .unthreaded, receipt: .read,
            evidence: ReadEvidence(userAction: .agentAccess(try ClientKey(bytes: Array(repeating: 1, count: 16)))))
        let command = try Command(mark, lane: .independent, origin: AgentSide.origin)
        _ = try await harness.submitter.submit(command)
        _ = try await harness.importer.importPending()
        let waiting = try await agent.status(of: command.id, MarkReadCommand.kind)
        if case .refused = outcome {
            harness.server.rejectNext(.forbidden, status: 403)
        }

        // Act
        try await harness.publish()
        let after = try await agent.status(of: command.id, MarkReadCommand.kind)

        // Assert
        #expect(waiting == .found(.running(.unmeasured)))
        switch outcome {
        case .published:
            #expect(after == .found(.succeeded(RegisteredSuccess(kind: MarkReadCommand.kind, success: RoomEventSuccess(room: room, event: try EventId("$m2"))))))
        case .refused: #expect(after == .found(.failed(.terminal(.rejected(Self.forbidden)))))
        }
    }

    /// `user`'s member event stating `membership`.
    static func member(_ user: UserId, _ membership: String) throws -> Decoded<TimelineEvent> {
        try RoomEvents.state("m.room.member", user.rawValue, #"{"membership":"\#(membership)"}"#, id: "$\(membership)-carol", in: SendHarness.room)
    }
}

/// The agent's side of an account the app owns: its own reader pool and inbox handle, and the registered kinds.
struct AgentSide {
    /// The agent's reader pool.
    let readers: ReaderPool
    /// The agent's inbox handle.
    let inbox: InboxWriter
    /// The status reader over DC's registered room kinds.
    let reader: OperationStatusReader
    /// The harness's submitter, which writes the commands the agent prepares.
    let submitter: InboxCommandSubmitter
    /// The harness's echoes.
    let submissions: OutgoingSubmissions

    /// The agent's side of `harness`'s account.
    static func open(_ harness: SendHarness) async throws -> AgentSide {
        try await open(harness.schema, submitter: harness.submitter, submissions: harness.submissions)
    }

    /// The agent's side of `schema`'s account, writing through `submitter`.
    static func open(
        _ schema: SchemaFixture, submitter: InboxCommandSubmitter? = nil, submissions: OutgoingSubmissions = OutgoingSubmissions()
    ) async throws -> AgentSide {
        let readers = try ReaderPool(store: schema.store, connections: ReaderCount(1), profile: .agent, sealing: schema.keys)
        let inbox = try await InboxWriter.open(schema.store.paths, profile: .agent, sealing: schema.keys, modules: .inbox)
        let kinds = try RegisteredKinds(RoomKindRegistrations.all + [KindRegistration(WithdrawCommand.self, intentKinds: [])])
        let writes = submitter ?? InboxCommandSubmitter(inbox: inbox, account: schema.store.account, role: .agent, signals: LocalOnlySignals(), localImports: ImportTrigger())
        return AgentSide(readers: readers, inbox: inbox, reader: OperationStatusReader(kinds: kinds), submitter: writes, submissions: submissions)
    }

    /// An agent-access origin.
    static let origin = CommandOrigin.agentAccess(
        AgentAccessOrigin(
            client: try! ClientKey(bytes: Array(repeating: 2, count: 16)), tool: try! CommandTag("tool"), arguments: try! ArgumentDigest(bytes: Array(repeating: 3, count: 32))))

    /// Writes `payload` to the inbox as the agent's command on `lane`, unimported.
    func submit<Payload: CommandPayload>(_ payload: Payload, lane: Lane, through harness: SendHarness) async throws -> CommandID {
        let command = try Command(payload, lane: lane, origin: Self.origin)
        _ = try await submitter.submit(command)
        return command.id
    }

    /// Writes `send` to the inbox as the agent's command, unimported.
    func submitSend(_ send: SendRoomEventCommand, through harness: SendHarness) async throws -> CommandID {
        try await SendSubmitter(submitter: submitter, submissions: submissions).submit(send, origin: Self.origin).id
    }

    /// The status of `id` of `kind`, as the agent reads it.
    func status(of id: CommandID, _ kind: CommandKindID) async throws -> OperationLookup {
        try await reader.status(of: id, kind: kind, readers: readers, inbox: inbox)
    }

    /// Fails `id`'s intent for `reason`, as the engine does when the server refuses its request for good.
    func fail(_ id: CommandID, _ reason: TerminalReason, harness: SendHarness) async throws {
        let kinds = harness.kinds
        try await harness.write { txn throws(StoreFailure) in
            guard case .found(let header) = try IntentRecords.header(of: IntentID(id), in: txn) else {
                throw .constraint(ConstraintName(kind: .storeInvariant, detail: "no intent to fail"))
            }
            try IntentWrites.fail(header, reason: reason, kinds: kinds, in: &txn)
        }
    }
}

/// One registered room kind's run through its statuses, read by the agent.
enum NonOwnerCase: String, CaseIterable, Sendable, CustomTestStringConvertible {
    /// A message the server accepts.
    case sendSucceeds
    /// A message the server refuses with 403.
    case sendRefused
    /// A message the server refuses with another code: the shared reason.
    case sendRefusedOtherwise
    /// A topic change the server accepts, whose event the store then holds in the room's state.
    case setStateSucceeds
    /// A topic change refused with 403.
    case setStateRefused
    /// An invite whose target the store then shows invited.
    case inviteSucceeds
    /// An invite refused with 403.
    case inviteRefused
    /// A kick of someone the store does not show in the room, refused with 403.
    case kickOfANonMember
    /// A kick of a joined member, refused with 403.
    case kickRefused
    /// A membership change that gave up: the shared reason.
    case membershipGaveUp
    /// A new direct chat the server creates, which the store then shows joined.
    case openDMSucceeds
    /// A new direct chat refused with 403.
    case openDMRefused
    /// A new direct chat whose creation gave up: the shared reason, not the kind's `not_permitted`.
    case openDMGaveUp
    /// A send's cancel while the send is still queued: the import cancels it.
    case cancelOutgoing
    /// A send's cancel once the send is no longer in the queue (its message came back from the server, or it was sent
    /// or cancelled already): the import cancels nothing, so the cancel came too late.
    case cancelTooLate
    /// A history fill of a gap the store no longer holds: the fill finds nothing to page and succeeds.
    case fillHistorySucceeds
    /// A history fill that gave up: its intent is handed back and removed, and its kept end reads the shared reason.
    case fillHistoryGaveUp

    /// The case's name.
    var testDescription: String { rawValue }

    /// The history fill both fill cases submit.
    static let fill = FillHistoryCommand(room: SendHarness.room, before: try! GapID(1), limit: try! HistoryFillLimit(30))

    /// The statuses the agent reads at each step.
    var expected: [OperationLookup] {
        let room = SendHarness.room
        let topic = try! EventType("m.room.topic")
        switch self {
        case .sendSucceeds:
            return [.found(.queued), .found(.waiting(.forOwner)), .found(.succeeded(RegisteredSuccess(kind: SendRoomEventCommand.kind, success: RoomEventSuccess(room: room, event: try! EventId("$fixed")))))]
        case .sendRefused: return [.found(.queued), .found(.waiting(.forOwner)), .found(.failed(AgentOperationStatusTests.sendRefused))]
        case .sendRefusedOtherwise: return [.found(.queued), .found(.waiting(.forOwner)), .found(.failed(.terminal(.rejected(try! ErrorCode("M_TOO_LARGE")))))]
        case .setStateSucceeds:
            let success = RegisteredSuccess(kind: SetStateCommand.kind, success: StateSuccess(room: room, eventType: topic, stateKey: StateKey(""), event: try! EventId("$state-1")))
            return [.found(.queued), .found(.running(.unmeasured)), .found(.running(.unmeasured)), .found(.succeeded(success)), .found(.succeeded(success))]
        case .setStateRefused: return [.found(.queued), .found(.running(.unmeasured)), .found(.failed(.registered(SetStateCommand.failureReasons[0])))]
        case .inviteSucceeds:
            let success = RegisteredSuccess(
                kind: MembershipCommand.kind, success: LiteralSuccess(["room": "!send:example.org", "person": "@carol:example.org", "membership": "invite"]))
            return [.found(.queued), .found(.running(.unmeasured)), .found(.succeeded(success))]
        case .openDMSucceeds:
            let success = RegisteredSuccess(kind: OpenDMCommand.kind, success: RoomSuccess(room: AgentOperationStatusTests.directChat))
            return [.found(.queued), .found(.running(.unmeasured)), .found(.running(.unmeasured)), .found(.succeeded(success))]
        case .inviteRefused, .kickRefused: return [.found(.queued), .found(.running(.unmeasured)), .found(.failed(AgentOperationStatusTests.membershipRefused))]
        case .kickOfANonMember: return [.found(.queued), .found(.running(.unmeasured)), .found(.failed(.registered(MembershipCommand.failureReasons[1])))]
        case .membershipGaveUp: return [.found(.queued), .found(.running(.unmeasured)), .found(.failed(.terminal(.gaveUp)))]
        case .openDMRefused: return [.found(.queued), .found(.running(.unmeasured)), .found(.failed(.registered(OpenDMCommand.failureReasons[0])))]
        case .openDMGaveUp: return [.found(.queued), .found(.running(.unmeasured)), .found(.failed(.terminal(.gaveUp)))]
        case .cancelOutgoing: return [.found(.queued), .found(.succeeded(RegisteredSuccess(kind: CancelOutgoingCommand.kind, success: RoomSuccess(room: room))))]
        case .cancelTooLate: return [.found(.queued), .found(.failed(.registered(CancelOutgoingCommand.tooLate)))]
        case .fillHistorySucceeds:
            return [.found(.queued), .found(.running(.unmeasured)), .found(.succeeded(RegisteredSuccess(kind: FillHistoryCommand.kind, success: RoomSuccess(room: room))))]
        case .fillHistoryGaveUp: return [.found(.queued), .found(.running(.unmeasured)), .found(.failed(.terminal(.gaveUp)))]
        }
    }

    /// Drives the case through the app's harness and reads the agent's status after each step.
    func drive(_ harness: SendHarness, _ agent: AgentSide) async throws -> [OperationLookup] {
        let room = SendHarness.room
        let lane = Lane.serial(.room(room))
        let carol = AgentOperationStatusTests.carol
        let forbidden = AgentOperationStatusTests.forbidden
        switch self {
        case .sendSucceeds, .sendRefused, .sendRefusedOtherwise:
            switch self {
            case .sendRefused: harness.server.refuse(1, with: .forbidden, status: 403)
            case .sendRefusedOtherwise: harness.server.refuse(1, with: .tooLarge, status: 413)
            case .sendSucceeds, .setStateSucceeds, .setStateRefused, .inviteSucceeds, .inviteRefused, .kickOfANonMember, .kickRefused, .membershipGaveUp,
                .openDMSucceeds, .openDMRefused, .openDMGaveUp, .cancelOutgoing, .cancelTooLate, .fillHistorySucceeds, .fillHistoryGaveUp:
                break
            }
            let send = SendRoomEventCommand(room: room, transaction: try TransactionId("fixed"), eventType: try EventType("m.room.message"), content: SendHarness.content("hi"))
            let id = try await agent.submitSend(send, through: harness)
            return try await steps(agent, id, SendRoomEventCommand.kind, harness) { step in
                switch step {
                case 0: _ = try await harness.importer.importPending()
                default: _ = try await harness.settle(IntentID(id))
                }
            }
        case .setStateSucceeds:
            let topic = SetStateCommand(room: room, eventType: try EventType("m.room.topic"), stateKey: StateKey(""), content: ["topic": "new"])
            let id = try await agent.submit(topic, lane: lane, through: harness)
            return try await steps(agent, id, SetStateCommand.kind, harness, count: 4) { step in
                switch step {
                case 0: _ = try await harness.importer.importPending()
                case 1: _ = try await harness.settle(IntentID(id))
                case 2:
                    let event = try RoomEvents.state("m.room.topic", "", #"{"topic":"new"}"#, id: "$state-1", in: room)
                    try await harness.join(room, state: try UnreadFixture.baseState(of: room) + [event])
                default: _ = try await harness.settle(IntentID(id))
                }
            }
        case .setStateRefused:
            let topic = SetStateCommand(room: room, eventType: try EventType("m.room.topic"), stateKey: StateKey(""), content: ["topic": "new"])
            let id = try await agent.submit(topic, lane: lane, through: harness)
            return try await failing(agent, id, SetStateCommand.kind, harness, reason: .rejected(forbidden))
        case .inviteSucceeds:
            let id = try await agent.submit(MembershipCommand(room: room, action: .invite(carol)), lane: lane, through: harness)
            return try await steps(agent, id, MembershipCommand.kind, harness) { step in
                switch step {
                case 0: _ = try await harness.importer.importPending()
                default: try await harness.join(room, state: try UnreadFixture.baseState(of: room) + [try AgentOperationStatusTests.member(carol, "invite")])
                }
            }
        case .inviteRefused:
            let id = try await agent.submit(MembershipCommand(room: room, action: .invite(carol)), lane: lane, through: harness)
            return try await failing(agent, id, MembershipCommand.kind, harness, reason: .rejected(forbidden))
        case .kickOfANonMember:
            let id = try await agent.submit(MembershipCommand(room: room, action: .kick(carol)), lane: lane, through: harness)
            return try await failing(agent, id, MembershipCommand.kind, harness, reason: .rejected(forbidden))
        case .kickRefused:
            try await harness.join(room, state: try UnreadFixture.baseState(of: room) + [try AgentOperationStatusTests.member(carol, "join")])
            let id = try await agent.submit(MembershipCommand(room: room, action: .kick(carol)), lane: lane, through: harness)
            return try await failing(agent, id, MembershipCommand.kind, harness, reason: .rejected(forbidden))
        case .membershipGaveUp:
            let id = try await agent.submit(MembershipCommand(room: room, action: .invite(carol)), lane: lane, through: harness)
            return try await failing(agent, id, MembershipCommand.kind, harness, reason: .gaveUp)
        case .openDMSucceeds:
            harness.server.createRooms(as: AgentOperationStatusTests.directChat)
            let id = try await agent.submit(OpenDMCommand(user: carol), lane: .independent, through: harness)
            return try await steps(agent, id, OpenDMCommand.kind, harness, count: 3) { step in
                switch step {
                case 0: _ = try await harness.importer.importPending()
                case 1: _ = try await harness.settle(IntentID(id))
                default:
                    try await harness.join(AgentOperationStatusTests.directChat)
                    _ = try await harness.settle(IntentID(id))
                }
            }
        case .openDMRefused:
            let id = try await agent.submit(OpenDMCommand(user: carol), lane: .independent, through: harness)
            return try await failing(agent, id, OpenDMCommand.kind, harness, reason: .rejected(forbidden))
        case .openDMGaveUp:
            let id = try await agent.submit(OpenDMCommand(user: carol), lane: .independent, through: harness)
            return try await failing(agent, id, OpenDMCommand.kind, harness, reason: .gaveUp)
        case .cancelOutgoing:
            let queued = try SendHarness.text("cancel me")
            _ = try await harness.submit(queued)
            let id = try await agent.submit(CancelOutgoingCommand(room: room, item: queued.transaction), lane: lane, through: harness)
            return try await steps(agent, id, CancelOutgoingCommand.kind, harness, count: 1) { _ in _ = try await harness.importer.importPending() }
        case .cancelTooLate:
            let id = try await agent.submit(CancelOutgoingCommand(room: room, item: .generate()), lane: lane, through: harness)
            return try await steps(agent, id, CancelOutgoingCommand.kind, harness, count: 1) { _ in _ = try await harness.importer.importPending() }
        case .fillHistorySucceeds:
            let id = try await agent.submit(Self.fill, lane: .independent, through: harness)
            return try await steps(agent, id, FillHistoryCommand.kind, harness) { step in
                switch step {
                case 0: _ = try await harness.importer.importPending()
                default: _ = try await harness.settle(IntentID(id))
                }
            }
        case .fillHistoryGaveUp:
            let id = try await agent.submit(Self.fill, lane: .independent, through: harness)
            return try await failing(agent, id, FillHistoryCommand.kind, harness, reason: .gaveUp)
        }
    }

    /// The status read before the first step and after each of `count` steps.
    private func steps(
        _ agent: AgentSide, _ id: CommandID, _ kind: CommandKindID, _ harness: SendHarness, count: Int = 2, _ step: (Int) async throws -> Void
    ) async throws -> [OperationLookup] {
        var statuses = [try await agent.status(of: id, kind)]
        for index in 0..<count {
            try await step(index)
            statuses.append(try await agent.status(of: id, kind))
        }
        return statuses
    }

    /// Queued, imported, then failed for `reason` as the engine records a definitive refusal.
    private func failing(_ agent: AgentSide, _ id: CommandID, _ kind: CommandKindID, _ harness: SendHarness, reason: TerminalReason) async throws -> [OperationLookup] {
        try await steps(agent, id, kind, harness) { step in
            switch step {
            case 0: _ = try await harness.importer.importPending()
            default: try await agent.fail(id, reason, harness: harness)
            }
        }
    }
}

/// A targeted membership value, the membership it leads to and another one.
enum TargetedCase: String, CaseIterable, Sendable, CustomTestStringConvertible {
    /// An invite.
    case invite
    /// A kick.
    case kick
    /// A ban.
    case ban
    /// An unban.
    case unban

    /// The case's name.
    var testDescription: String { rawValue }

    /// The value.
    var action: MembershipAction {
        let carol = AgentOperationStatusTests.carol
        return switch self {
        case .invite: .invite(carol)
        case .kick: .kick(carol)
        case .ban: .ban(carol)
        case .unban: .unban(carol)
        }
    }

    /// The membership the change leads to.
    var leadsTo: String {
        switch self {
        case .invite: "invite"
        case .kick, .unban: "leave"
        case .ban: "ban"
        }
    }

    /// The success the change reports once it holds: carol and the membership it leads to.
    var success: JSONValue {
        ["room": "!send:example.org", "person": "@carol:example.org", "membership": .string(leadsTo)]
    }

    /// A membership the change does not lead to (where it starts).
    var other: String {
        switch self {
        case .invite, .ban: "join"
        case .kick: "join"
        case .unban: "ban"
        }
    }
}

/// Every value of each registered kind, driven to its success.
enum RegisteredValue: String, CaseIterable, Sendable, CustomTestStringConvertible {
    /// `MembershipCommand.join`.
    case join
    /// `MembershipCommand.leave`.
    case leave
    /// `MembershipCommand.knock`.
    case knock
    /// `MembershipCommand.forget`.
    case forget
    /// `MembershipCommand.invite`.
    case invite
    /// `MembershipCommand.kick`.
    case kick
    /// `MembershipCommand.ban`.
    case ban
    /// `MembershipCommand.unban`.
    case unban
    /// A topic change (`roomSettings`).
    case topic
    /// A power-level change (`moderation`).
    case powerLevels
    /// A message.
    case send
    /// An attachment: `sync.sendRoomEvent`'s media form over a staged encrypted file (DC 12.5).
    case attachment
    /// A new direct chat (`sync.openDM`).
    case openDM
    /// A send's cancel.
    case cancelOutgoing
    /// A withdrawal of a queued command (`work.withdrawCommand`).
    case withdraw
    /// A history fill (`sync.fillHistory`) of a gap the store no longer holds.
    case fillHistory

    /// The case's name.
    var testDescription: String { rawValue }

    /// The membership value, for the membership cases.
    private var membership: MembershipCommand? {
        let carol = AgentOperationStatusTests.carol
        let via = [try! ServerName("example.org")]
        let action: MembershipAction
        switch self {
        case .join: action = .join(via: via)
        case .leave: action = .leave
        case .knock: action = .knock(via: via)
        case .forget: action = .forget
        case .invite: action = .invite(carol)
        case .kick: action = .kick(carol)
        case .ban: action = .ban(carol)
        case .unban: action = .unban(carol)
        case .topic, .powerLevels, .send, .attachment, .openDM, .cancelOutgoing, .withdraw, .fillHistory: return nil
        }
        return MembershipCommand(room: SendHarness.room, action: action)
    }

    /// The state change, for the state cases.
    private var state: SetStateCommand? {
        switch self {
        case .topic: SetStateCommand(room: SendHarness.room, eventType: try! EventType("m.room.topic"), stateKey: StateKey(""), content: ["topic": "new"])
        case .powerLevels:
            SetStateCommand(room: SendHarness.room, eventType: try! EventType("m.room.power_levels"), stateKey: StateKey(""), content: ["users_default": 0])
        case .join, .leave, .knock, .forget, .invite, .kick, .ban, .unban, .send, .attachment, .openDM, .cancelOutgoing, .withdraw, .fillHistory: nil
        }
    }

    /// The message, for the send case.
    private static let message = SendRoomEventCommand(
        room: SendHarness.room, transaction: try! TransactionId("value"), eventType: try! EventType("m.room.message"), content: SendHarness.content("hi"))

    /// The cancel, for its case: of `cancelled`, a send the owner queued before (a cancel of an item no longer in the
    /// queue is declined, `too_late_to_cancel`, and never succeeds).
    private static let cancel = CancelOutgoingCommand(room: SendHarness.room, item: cancelled.transaction)

    /// The queued send the cancel case cancels.
    private static let cancelled = SendRoomEventCommand(
        room: SendHarness.room, transaction: try! TransactionId("cancelled"), eventType: try! EventType("m.room.message"), content: SendHarness.content("never sent"))

    /// The direct chat, for its case.
    private static let directChat = OpenDMCommand(user: AgentOperationStatusTests.carol)

    /// The history fill, for its case.
    private static let fill = FillHistoryCommand(room: SendHarness.room, before: try! GapID(1), limit: try! HistoryFillLimit(30))

    /// The command the withdrawal case withdraws while it is queued.
    private static let withdrawnTarget = try! CommandID(bytes: Array(repeating: 7, count: 16))

    /// The command kind.
    var kind: CommandKindID {
        if membership != nil {
            return MembershipCommand.kind
        }
        if state != nil {
            return SetStateCommand.kind
        }
        switch self {
        case .send, .attachment: return SendRoomEventCommand.kind
        case .openDM: return OpenDMCommand.kind
        case .withdraw: return WithdrawCommand.kind
        case .fillHistory: return FillHistoryCommand.kind
        case .join, .leave, .knock, .forget, .invite, .kick, .ban, .unban, .topic, .powerLevels, .cancelOutgoing: return CancelOutgoingCommand.kind
        }
    }

    /// The preview read back from the intent: none for the kinds that make no intent of the command.
    var preview: PreviewLookup {
        if let membership {
            return .preview(membership.preview)
        }
        if let state {
            return .preview(state.preview)
        }
        switch self {
        case .send, .attachment: return .preview(Self.message.preview)
        case .openDM: return .preview(Self.directChat.preview)
        case .fillHistory: return .preview(Self.fill.preview)
        case .join, .leave, .knock, .forget, .invite, .kick, .ban, .unban, .topic, .powerLevels, .cancelOutgoing, .withdraw: return .unavailable
        }
    }

    /// The status once imported, before the success condition holds.
    var before: OperationLookup {
        switch self {
        case .join, .cancelOutgoing, .withdraw: .found(.succeeded(success))
        case .leave, .knock, .forget, .invite, .kick, .ban, .unban, .topic, .powerLevels, .openDM, .fillHistory: .found(.running(.unmeasured))
        case .send, .attachment: .found(.waiting(.forOwner))
        }
    }

    /// The kind's success as AA 6.3 encodes it, written out as the JSON object the agent reads.
    var successJSON: JSONValue {
        let room: JSONValue = "!send:example.org"
        switch self {
        case .join: return ["room": room, "person": "@me:example.org", "membership": "join"]
        case .leave: return ["room": room, "person": "@me:example.org", "membership": "leave"]
        case .knock: return ["room": room, "person": "@me:example.org", "membership": "knock"]
        case .forget: return ["room": room, "person": "@me:example.org", "membership": "leave"]
        case .invite: return ["room": room, "person": "@carol:example.org", "membership": "invite"]
        case .kick: return ["room": room, "person": "@carol:example.org", "membership": "leave"]
        case .ban: return ["room": room, "person": "@carol:example.org", "membership": "ban"]
        case .unban: return ["room": room, "person": "@carol:example.org", "membership": "leave"]
        case .topic: return ["room": room, "type": "m.room.topic", "key": "", "event": "$state-1"]
        case .powerLevels: return ["room": room, "type": "m.room.power_levels", "key": "", "event": "$state-1"]
        case .send: return ["room": room, "event": "$value"]
        case .attachment: return ["room": room, "event": "$attachment"]
        case .openDM: return ["room": "!dm:example.org"]
        case .cancelOutgoing: return ["room": room]
        case .withdraw: return ["target": "07070707070707070707070707070707"]
        case .fillHistory: return ["room": room]
        }
    }

    /// The kind's success, carrying `successJSON`.
    var success: RegisteredSuccess {
        RegisteredSuccess(kind: kind, success: LiteralSuccess(successJSON))
    }

    /// Writes the value to the inbox as the agent's command (the withdrawal after the command it withdraws).
    func submit(_ harness: SendHarness, _ agent: AgentSide) async throws -> CommandID {
        let lane = Lane.serial(.room(SendHarness.room))
        if let membership {
            return try await agent.submit(membership, lane: lane, through: harness)
        }
        if let state {
            return try await agent.submit(state, lane: lane, through: harness)
        }
        switch self {
        case .send:
            return try await agent.submitSend(Self.message, through: harness)
        case .attachment:
            let file = try SendLimitFailureTests.stage(Data("a picture".utf8), into: harness.staging)
            let send = SendRoomEventCommand(
                room: SendHarness.room, transaction: try TransactionId("attachment"), eventType: try EventType("m.room.message"),
                content: JSONObject(members: [JSONObject.Member(key: "msgtype", value: "m.image"), JSONObject.Member(key: "body", value: "p.png")]),
                kind: .media, attachment: .media(MediaFiles(file: file, thumbnail: nil)))
            return try await agent.submitSend(send, through: harness)
        case .openDM:
            harness.server.createRooms(as: AgentOperationStatusTests.directChat)
            return try await agent.submit(Self.directChat, lane: .independent, through: harness)
        case .withdraw:
            let topic = SetStateCommand(room: SendHarness.room, eventType: try EventType("m.room.topic"), stateKey: StateKey(""), content: ["topic": "never"])
            let target = Command(
                id: Self.withdrawnTarget, kind: SetStateCommand.kind, payloadVersion: try PayloadVersionRange(SetStateCommand.payloadVersions).current, lane: lane,
                origin: AgentSide.origin, payload: topic.jsonValue(), trace: TraceID.random())
            _ = try await agent.submitter.submit(target)
            return try await agent.submit(WithdrawCommand(target: Self.withdrawnTarget), lane: .independent, through: harness)
        case .fillHistory:
            return try await agent.submit(Self.fill, lane: .independent, through: harness)
        case .join, .leave, .knock, .forget, .invite, .kick, .ban, .unban, .topic, .powerLevels, .cancelOutgoing:
            _ = try await harness.submit(Self.cancelled)
            return try await agent.submit(Self.cancel, lane: lane, through: harness)
        }
    }

    /// Makes the value's success condition hold: a membership's intent succeeds (the engine deletes it after observing
    /// the change), a state change is sent and the store then holds the returned event in the room's state, a message or
    /// an attachment is sent, a direct chat is created and then shown joined; a cancel and a withdrawal are done at
    /// import.
    func complete(_ id: CommandID, _ harness: SendHarness, _ agent: AgentSide) async throws {
        if membership != nil {
            try await harness.write { txn throws(StoreFailure) in
                guard case .found(let header) = try IntentRecords.header(of: IntentID(id), in: txn) else {
                    throw .constraint(ConstraintName(kind: .storeInvariant, detail: "no intent to succeed"))
                }
                try IntentWrites.succeed(header, retention: .delete, in: &txn)
            }
            return
        }
        if let state {
            _ = try await harness.settle(IntentID(id))
            let content = String(decoding: state.content.jsonValue().encoded(), as: UTF8.self)
            let event = try RoomEvents.state(state.eventType.rawValue, "", content, id: "$state-1", in: SendHarness.room)
            try await harness.join(SendHarness.room, state: try UnreadFixture.baseState(of: SendHarness.room) + [event])
            _ = try await harness.settle(IntentID(id))
            return
        }
        switch self {
        case .send, .attachment, .fillHistory:
            _ = try await harness.settle(IntentID(id))
        case .openDM:
            _ = try await harness.settle(IntentID(id))
            try await harness.join(AgentOperationStatusTests.directChat)
            _ = try await harness.settle(IntentID(id))
        case .join, .leave, .knock, .forget, .invite, .kick, .ban, .unban, .topic, .powerLevels, .cancelOutgoing, .withdraw:
            break
        }
    }
}

/// A success written out as the JSON object a kind's `Success` must encode, so a test compares the encoding itself.
struct LiteralSuccess: KindSuccess {
    /// The JSON object.
    let value: JSONValue

    /// The success `value`.
    init(_ value: JSONValue) {
        self.value = value
    }

    /// Decodes any JSON value.
    init(json: JSONView) throws(JSONDecodingError) {
        value = try json.value()
    }

    /// The JSON object as written.
    func jsonValue() -> JSONValue {
        value
    }
}

/// How the server answers a read marker's publication.
enum MarkerOutcome: String, Sendable, CustomTestStringConvertible {
    /// It takes it.
    case published
    /// It refuses it with 403.
    case refused

    /// The case's name.
    var testDescription: String { rawValue }
}
