import FabricCore
import FabricJSON
import FabricStore
import FabricTestScratchTesting
import FabricTestTime
@testable import FabricWork
import Synchronization
import Testing

/// `OperationStatusReader` and `work.withdrawCommand` (agent access 6.3, 7.3, CR-W12-50): a command's status read from
/// committed data alone (the inbox row, the withdrawal marker, the intent with its park or terminal reason, and the
/// kind's registered reading), and a withdrawal that drops its target before import whatever page either row is on.
@Suite(.scratchDirectory) struct OperationStatusTests {
    /// A command in the inbox is `queued`; imported it is `running`; parked on user-interactive auth it needs the user
    /// in the park's sheet; parked signed out it waits for sign-in; failed with 403 it carries the kind's own reason for it; succeeded
    /// with its row kept it carries the kind's own success value; succeeded with its row deleted the kind's data still
    /// says so; a command nothing names is `unknown`.
    @Test func statusFollowsTheInboxTheIntentAndTheKind() async throws {
        // Arrange
        let rig = try await StatusRig.make()
        let room = try TestRooms.r()
        let forbidden = try ErrorCode("M_FORBIDDEN")
        let origin = try StatusRig.agentOrigin()
        let commands = try (0..<6).map { index in
            try Command(SendCommand(room: room, body: "message \(index)", txnId: .generate()), lane: .independent, origin: origin)
        }
        for command in commands {
            _ = try await rig.submitter.submit(command)
        }
        let queued = try await rig.status(of: commands[0].id)
        _ = try await rig.importer.importPending()
        let running = try await rig.status(of: commands[0].id)
        try await rig.change(commands[1].id) { header, txn throws(StoreFailure) in try IntentWrites.park(header, reason: .interactiveAuthRequired, in: &txn) }
        try await rig.change(commands[2].id) { header, txn throws(StoreFailure) in try IntentWrites.park(header, reason: .signedOut, in: &txn) }
        try await rig.change(commands[3].id) { header, txn throws(StoreFailure) in
            try IntentWrites.fail(header, reason: .rejected(forbidden), kinds: rig.kinds, in: &txn)
        }
        try await rig.change(commands[4].id) { header, txn throws(StoreFailure) in try IntentWrites.succeed(header, retention: .keepForDisplay, in: &txn) }
        try await rig.change(commands[5].id) { header, txn throws(StoreFailure) in try IntentWrites.succeed(header, retention: .delete, in: &txn) }
        _ = ProbeSends.delivered.withLock { $0.insert(commands[5].id) }

        // Act
        let statuses = try await commands.dropFirst().asyncMap { try await rig.status(of: $0.id) }
        let unknown = try await rig.status(of: CommandID.random())

        // Assert
        #expect(queued == .found(.queued))
        #expect(running == .found(.running(.unmeasured)))
        #expect(
            statuses[0]
                == .found(
                    .needsUser(
                        NeedsUserReason(
                            wait: .forYouInFabric, sentence: "Fabric needs your password to finish this.", destination: .parkedIntent(commands[1].id),
                            answer: .parkSheet(.interactiveAuthRequired)))))
        #expect(statuses[1] == .found(.waiting(.forSignIn)))
        #expect(statuses[2] == .found(.failed(.registered(SendCommand.failureReasons[0]))))
        #expect(statuses[3] == .found(.succeeded(RegisteredSuccess(kind: SendCommand.kind, success: ProbeSent(room: room)))))
        #expect(statuses[4] == .found(.succeeded(RegisteredSuccess(kind: SendCommand.kind, success: ProbeSent(room: room)))))
        #expect(unknown == .unknown)
    }

    /// An agent command whose intent row the engine deleted at success is read from the payload the importer kept: its
    /// kind's data shows the effect (succeeded) or does not yet (running); a user's command of the same kind keeps no
    /// payload, so the same deletion leaves it `unknown`.
    @Test func deletedSuccessIsReadFromTheKeptPayload() async throws {
        // Arrange
        let rig = try await StatusRig.make()
        let room = try TestRooms.r()
        let shown = try Command(SendCommand(room: room, body: "shown", txnId: .generate()), lane: .independent, origin: try StatusRig.agentOrigin())
        let pending = try Command(SendCommand(room: room, body: "pending", txnId: .generate()), lane: .independent, origin: try StatusRig.agentOrigin())
        let users = try Command(SendCommand(room: room, body: "users", txnId: .generate()), lane: .independent, origin: .ui)
        for command in [shown, pending, users] {
            _ = try await rig.submitter.submit(command)
        }
        _ = try await rig.importer.importPending()
        for command in [shown, pending, users] {
            try await rig.change(command.id) { header, txn throws(StoreFailure) in try IntentWrites.succeed(header, retention: .delete, in: &txn) }
        }
        ProbeSends.delivered.withLock { $0.formUnion([shown.id, users.id]) }

        // Act
        let statuses = try await [shown, pending, users].asyncMap { try await rig.status(of: $0.id) }

        // Assert
        #expect(
            statuses == [
                .found(.succeeded(RegisteredSuccess(kind: SendCommand.kind, success: ProbeSent(room: room)))), .found(.running(.unmeasured)), .unknown,
            ])
    }

    /// An agent command whose intent row the engine deletes without a success keeps its outcome: a pending one
    /// cancelled reads `cancelled`, a failed one dismissed keeps its failure (the kind's own reason for a 403, the shared
    /// reason otherwise), and a user's command cancelled the same way keeps nothing and reads `unknown`.
    @Test func deletedCancelOrDismissalKeepsTheOutcome() async throws {
        // Arrange
        let rig = try await StatusRig.make()
        let room = try TestRooms.r()
        let origin = try StatusRig.agentOrigin()
        let pending = try Command(SendCommand(room: room, body: "pending", txnId: .generate()), lane: .independent, origin: origin)
        let refused = try Command(SendCommand(room: room, body: "refused", txnId: .generate()), lane: .independent, origin: origin)
        let gaveUp = try Command(SendCommand(room: room, body: "gave up", txnId: .generate()), lane: .independent, origin: origin)
        let users = try Command(SendCommand(room: room, body: "users", txnId: .generate()), lane: .independent, origin: .ui)
        for command in [pending, refused, gaveUp, users] {
            _ = try await rig.submitter.submit(command)
        }
        _ = try await rig.importer.importPending()
        let forbidden = try ErrorCode("M_FORBIDDEN")
        try await rig.change(refused.id) { header, txn throws(StoreFailure) in
            try IntentWrites.fail(header, reason: .rejected(forbidden), kinds: rig.kinds, in: &txn)
        }
        try await rig.change(gaveUp.id) { header, txn throws(StoreFailure) in try IntentWrites.fail(header, reason: .gaveUp, kinds: rig.kinds, in: &txn) }
        let control = IntentControl(kinds: rig.kinds)

        // Act
        for command in [pending, refused, gaveUp, users] {
            try await rig.change(command.id) { header, txn throws(StoreFailure) in _ = try control.cancel(header.id, in: &txn) }
        }
        let statuses = try await [pending, refused, gaveUp, users].asyncMap { try await rig.status(of: $0.id) }
        let rows = try await rig.owner.allIntents()

        // Assert
        #expect(rows.isEmpty)
        #expect(
            statuses == [
                .found(.cancelled), .found(.failed(.registered(SendCommand.failureReasons[0]))), .found(.failed(.terminal(.gaveUp))), .unknown,
            ])
    }

    /// A withdrawal drops its target unimported, on the same page or on a later one: no intent, its handler never
    /// runs, the target's status reads `cancelled`, both rows leave the inbox; a target already imported is left alone.
    @Test func withdrawnCommandIsNeverImported() async throws {
        // Arrange
        let rig = try await StatusRig.make(pageSize: 2)
        let room = try TestRooms.r()
        let early = try Command(SendCommand(room: room, body: "early", txnId: .generate()), lane: .serial(.room(room)), origin: .ui)
        let kept = try Command(SendCommand(room: room, body: "kept", txnId: .generate()), lane: .serial(.room(room)), origin: .ui)
        let filler = try Command(SendCommand(room: room, body: "filler", txnId: .generate()), lane: .serial(.room(room)), origin: .ui)
        _ = try await rig.submitter.submit(kept)
        _ = try await rig.importer.importPending()
        for command in [early, filler] {
            _ = try await rig.submitter.submit(command)
        }
        for target in [early.id, kept.id] {
            _ = try await rig.submitter.submit(try Command(WithdrawCommand(target: target), lane: .independent, origin: .ui))
        }

        // Act
        let report = try await rig.importer.importPending()
        let intents = try await rig.owner.allIntents().map(\.id)

        // Assert
        #expect(!intents.contains(IntentID(early.id)))
        #expect(Set(intents) == [IntentID(kept.id), IntentID(filler.id)])
        #expect(try await rig.status(of: early.id) == .found(.cancelled))
        #expect(try await rig.status(of: kept.id) == .found(.running(.unmeasured)))
        #expect(report.imported.contains(filler.id))
        #expect(!report.imported.contains(early.id))
        #expect(try await readableRows(rig.inbox).isEmpty)
    }

    /// A withdrawal imported after its target ran never marks it: the target was imported, its tombstone pruned by a
    /// later call and its intent deleted when it succeeded, so its row has left the inbox; the withdrawal is dropped,
    /// nothing is marked withdrawn, and the target's status is its kind's reading (succeeded), not `cancelled`.
    @Test func withdrawalAfterTheTargetRanLeavesItsStatusAlone() async throws {
        // Arrange
        let rig = try await StatusRig.make()
        let room = try TestRooms.r()
        let target = try Command(SendCommand(room: room, body: "ran", txnId: .generate()), lane: .independent, origin: try StatusRig.agentOrigin())
        _ = try await rig.submitter.submit(target)
        _ = try await rig.importer.importPending()
        _ = try await rig.importer.importPending()
        try await rig.change(target.id) { header, txn throws(StoreFailure) in try IntentWrites.succeed(header, retention: .delete, in: &txn) }
        _ = ProbeSends.delivered.withLock { $0.insert(target.id) }
        let withdrawal = try Command(WithdrawCommand(target: target.id), lane: .independent, origin: .ui)
        _ = try await rig.submitter.submit(withdrawal)

        // Act
        let report = try await rig.importer.importPending()
        let marked = try await rig.owner.readers.read { snapshot throws(StoreFailure) in try WithdrawnCommands.isWithdrawn(target.id, in: snapshot) }.value

        // Assert
        #expect(report.imported == [withdrawal.id])
        #expect(!marked)
        #expect(try await rig.status(of: target.id) == .found(.succeeded(RegisteredSuccess(kind: SendCommand.kind, success: ProbeSent(room: room)))))
        #expect(try await readableRows(rig.inbox).isEmpty)
    }

    /// An inbox row whose origin this build does not know (a newer build's agent-access origin, AA-P8) stays in the
    /// inbox with no tombstone and holds its lane, while an `agentAccess` origin this build knows is imported with the
    /// origin kept on the intent (BB-A30 variant).
    @Test func olderImporterLeavesAgentAccessCommandsInTheInbox() async throws {
        // Arrange
        let rig = try await StatusRig.make()
        let room = try TestRooms.r()
        let origin = CommandOrigin.agentAccess(
            AgentAccessOrigin(
                client: try ClientKey(bytes: Array(repeating: 7, count: 16)), tool: try CommandTag("send_message"),
                arguments: try ArgumentDigest(bytes: Array(repeating: 9, count: 32))))
        let known = try Command(SendCommand(room: room, body: "known", txnId: .generate()), lane: .independent, origin: origin)
        let newer = InboxCommand(
            id: CommandID.random(), kind: InboxCommandKind(SendCommand.kind.rawValue), payloadVersion: try PayloadVersion(1),
            lane: .serial(Lane.serial(.room(room)).storedText ?? ""),
            envelope: (["origin": ["type": "agentAccessV2", "client": "00"], "payload": known.payload] as JSONValue).encoded(), origin: .agent,
            trace: TraceID.random())
        let behind = try Command(SendCommand(room: room, body: "behind", txnId: .generate()), lane: .serial(.room(room)), origin: .ui)
        _ = try await rig.inbox.append(newer)
        _ = try await rig.submitter.submit(behind)
        _ = try await rig.submitter.submit(known)

        // Act
        let report = try await rig.importer.importPending()
        let left = try await readableRows(rig.inbox).map(\.id)
        let source = try await rig.owner.source(IntentID(known.id))

        // Assert
        #expect(report.imported == [known.id])
        #expect(left == [newer.id, behind.id])
        #expect(try await rig.owner.tombstoneCount() == 1)
        #expect(source == .found(.command(origin)))
    }
}

extension OperationStatusTests {
    /// `agentOperations` lists only live intents of agent-access origin, oldest first, each with its status and origin,
    /// and reads each one's preview back from its intent: a UI send and a finished agent send are left out.
    @Test func agentOperationsListOnlyLiveAgentAccessIntents() async throws {
        // Arrange
        let rig = try await StatusRig.make()
        let room = try TestRooms.r()
        let origin = AgentAccessOrigin(
            client: try ClientKey(bytes: Array(repeating: 3, count: 16)), tool: try CommandTag("send_message"), arguments: try ArgumentDigest(bytes: Array(repeating: 4, count: 32)))
        let parked = try Command(SendCommand(room: room, body: "parked", txnId: .generate()), lane: .independent, origin: .agentAccess(origin))
        let user = try Command(SendCommand(room: room, body: "user", txnId: .generate()), lane: .independent, origin: .ui)
        let finished = try Command(SendCommand(room: room, body: "finished", txnId: .generate()), lane: .independent, origin: .agentAccess(origin))
        for command in [parked, user, finished] {
            _ = try await rig.submitter.submit(command)
        }
        _ = try await rig.importer.importPending()
        try await rig.change(parked.id) { header, txn throws(StoreFailure) in try IntentWrites.park(header, reason: .blockedByPolicy, in: &txn) }
        try await rig.change(finished.id) { header, txn throws(StoreFailure) in try IntentWrites.succeed(header, retention: .keepForDisplay, in: &txn) }
        let kinds = rig.registered

        // Act
        let operations = try await rig.owner.readers.read { snapshot throws(StoreFailure) in try kinds.agentOperations(in: snapshot) }.value
        let preview = try await rig.owner.readers.read { snapshot throws(StoreFailure) in try kinds.preview(of: parked.id, in: snapshot) }.value

        // Assert
        #expect(operations.map(\.command) == [parked.id])
        #expect(operations.first?.origin == origin)
        #expect(operations.first?.status.isTerminal == false)
        if case .needsUser(let reason) = operations.first?.status {
            #expect(reason.destination == .parkedIntent(parked.id))
        } else {
            Issue.record("the parked operation does not need the user")
        }
        #expect(preview == .preview(CommandPreview(rows: [PreviewRow(label: "Conversation", value: .conversation(room))], stepLine: .none)))
    }
}

/// A store, an inbox, an importer and a status reader over the test send kind registered as `ProbeSends`.
struct StatusRig {
    /// The owner.
    let owner: Owner
    /// The inbox.
    let inbox: InboxWriter
    /// Writes commands.
    let submitter: InboxCommandSubmitter
    /// Imports them.
    let importer: CommandImporter
    /// The intent kinds.
    let kinds: IntentKindRegistry
    /// Reads statuses.
    let reader: OperationStatusReader
    /// The registered kinds the reader reads.
    let registered: RegisteredKinds

    /// A rig over a fresh store, importing `pageSize` rows per page.
    static func make(pageSize: Int = 256) async throws -> StatusRig {
        let fixture = try await WorkFixture.fresh()
        let owner = try await fixture.owner()
        let inbox = try await fixture.inbox()
        let kinds = try TestRegistry.kinds(server: FakeServer())
        let submitter = InboxCommandSubmitter(inbox: inbox, account: fixture.account, role: .app, signals: SilentSignals(), localImports: ImportTrigger())
        let importer = CommandImporter(
            inbox: inbox, writer: owner.writer, handlers: try TestRegistry.handlers(kinds: kinds), time: ManualTimeSource().timeSource, pageSize: try ImportPageSize(pageSize))
        let registered = try RegisteredKinds([KindRegistration(SendCommand.self, intentKinds: [SendKind.id]), KindRegistration(WithdrawCommand.self, intentKinds: [])])
        return StatusRig(owner: owner, inbox: inbox, submitter: submitter, importer: importer, kinds: kinds, reader: OperationStatusReader(kinds: registered), registered: registered)
    }

    /// An agent-access origin, whose commands' payloads the importer keeps for their status.
    static func agentOrigin() throws -> CommandOrigin {
        .agentAccess(
            AgentAccessOrigin(
                client: try ClientKey(bytes: Array(repeating: 5, count: 16)), tool: try CommandTag("send_message"),
                arguments: try ArgumentDigest(bytes: Array(repeating: 6, count: 32))))
    }

    /// The status of `id`, read as any process reads it.
    func status(of id: CommandID) async throws -> OperationLookup {
        try await reader.status(of: id, kind: SendCommand.kind, readers: owner.readers, inbox: inbox)
    }

    /// Applies `change` to the intent of `id` in one transaction.
    func change(_ id: CommandID, _ change: @escaping @Sendable (IntentHeader, inout WriteTransaction) throws(StoreFailure) -> Void) async throws {
        try await owner.write { txn throws(StoreFailure) in
            guard case .found(let header) = try IntentRecords.header(of: IntentID(id), in: txn) else {
                throw .constraint(ConstraintName(kind: .storeInvariant, detail: "no intent to change"))
            }
            try change(header, &txn)
        }
    }
}

/// The test send's success: the room it was sent to.
struct ProbeSent: KindSuccess {
    /// The room.
    let room: RoomId

    /// A success in `room`.
    init(room: RoomId) {
        self.room = room
    }

    /// Decodes `{"room"}`.
    init(json: JSONView) throws(JSONDecodingError) {
        room = try json.decode(RoomId.self, at: "room")
    }

    /// Encodes `{"room"}`.
    func jsonValue() -> JSONValue {
        ["room": room.jsonValue()]
    }
}

/// The deleted sends the test send kind's own data names (its stand-in for DC's outgoing rows).
enum ProbeSends {
    /// The commands delivered with their intent rows deleted.
    static let delivered = Mutex<Set<CommandID>>([])
}

/// The test send kind as a registered payload: `converse`, succeeding with its room.
extension SendCommand: RegisteredCommandPayload {
    /// The room.
    typealias Success = ProbeSent

    /// A message send.
    var actionClass: PayloadActionClass {
        .is(.converse)
    }

    /// The conversation and the message.
    var preview: CommandPreview {
        CommandPreview(rows: [PreviewRow(label: "Conversation", value: .conversation(room)), PreviewRow(label: "Message", value: .messageContent)], stepLine: .none)
    }

    /// Any context.
    static let submission = SubmissionRule.anyContext
    /// The agent submits it.
    static let consent = ConsentRule.agentSubmits
    /// The server's refusal.
    static let failureReasons = [KindFailureReason(code: "not_permitted", retry: .final, sentence: "The server did not let you send this message.")]
    /// It waits for the network.
    static let waits = [RegisteredWait(reason: .forNetwork, bound: "the send's retry policy")]
    /// Before import only.
    static let cancelRule = CancelRule.beforeImportOnly

    /// The server's 403 is `not_permitted`; any other reason is the shared one.
    static func failure(of reason: TerminalReason, payload: SendCommand, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> FailureMeaning {
        guard case .rejected(let code) = reason, code.rawValue == "M_FORBIDDEN" else {
            return .shared
        }
        return .registered(failureReasons[0])
    }

    /// A succeeded row's room, from its payload.
    static func reading(of intent: IntentHeader, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> KindReading<ProbeSent> {
        guard intent.state == .succeeded, case .found(let payload) = try IntentRecords.payload(of: intent.id, as: SendKind.self, in: snapshot) else {
            return .followIntent
        }
        return .succeeded(ProbeSent(room: payload.room))
    }

    /// The conversation, from the intent.
    static func preview(of intent: IntentHeader, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> PreviewLookup {
        guard case .found(let payload) = try IntentRecords.payload(of: intent.id, as: SendKind.self, in: snapshot) else {
            return .unavailable
        }
        return .preview(CommandPreview(rows: [PreviewRow(label: "Conversation", value: .conversation(payload.room))], stepLine: .none))
    }

    /// A delivered command whose row is gone succeeded in its payload's room.
    static func reading(afterIntentOf command: CommandID, payload: SendCommand, after: AfterIntent, in snapshot: borrowing ReadTransaction)
        throws(StoreFailure) -> FinishedReading<ProbeSent>
    {
        guard ProbeSends.delivered.withLock({ $0.contains(command) }) else {
            return .notYetVisible
        }
        return .succeeded(ProbeSent(room: payload.room))
    }
}

extension Sequence {
    /// The elements mapped by an async transform, in order.
    func asyncMap<T>(_ transform: (Element) async throws -> T) async rethrows -> [T] {
        var mapped: [T] = []
        for element in self {
            mapped.append(try await transform(element))
        }
        return mapped
    }
}
