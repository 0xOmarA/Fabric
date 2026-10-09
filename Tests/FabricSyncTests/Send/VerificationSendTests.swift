import FabricAPI
import FabricCore
import FabricE2EE
import FabricJSON
import FabricProtocol
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricWork
import Testing

/// EI's in-room verification events through DC's send pipeline (EI 1.18, 1.24; DC 12.1): they go out on the room's
/// verification lane, never behind a room message that has not gone out, and a sent request's event ID becomes
/// its flow's ID. The scripted server answers each `PUT` with `$<txnId>`.
@Suite(.scratchDirectory)
struct VerificationSendTests {
    /// While a room message's `PUT` is held in flight, a `m.key.verification.ready` the transport queued for the same
    /// room still goes out, with its content as EI built it, from an intent on the room's verification lane and an
    /// `outgoing` row of kind `verification`.
    @Test func verificationEventGoesOutWhileARoomMessageAheadIsInFlight() async throws {
        // Arrange
        let harness = try await SendHarness.make()
        let message = try SendHarness.text("ahead")
        harness.server.hold(message.transaction)
        try await harness.submit(message)
        let transport = VerificationRoomSends(account: SendHarness.me, creator: IntentCreator(kinds: harness.kinds))
        let ready = try Self.readyContent()
        let bob = try UserId("@bob:example.org")
        let room = SendHarness.room
        let outcome = try await harness.write { txn throws(StoreFailure) in
            try transport.send(.ready, content: ready, to: bob, in: room, in: &txn)
        }
        let queued = try await harness.read { snapshot throws(StoreFailure) in try snapshot.query(VerificationSendProbe.rows, NoBindings()) }

        // Act
        try await harness.withEngine {
            try await harness.until("the message's PUT is held") { harness.server.held == 1 }
            try await harness.until("the ready goes out") { harness.server.puts.contains { $0.eventType == "m.key.verification.ready" } }
        }
        let puts = harness.server.puts
        let verification = puts.first { $0.eventType == "m.key.verification.ready" }

        // Assert
        #expect(outcome == .queued)
        #expect(queued == [VerificationSendRow(kind: OutgoingKind.verification.rawValue, lane: LaneKey.verification(room).encoded)])
        #expect(puts.map(\.transaction).contains(message.transaction))
        #expect(try verification.map { try JSONDocument.parse($0.body).root.value() } == ready)
    }

    /// A request sent on the verification lane is handed to EI when the server answers: the flow exists under the
    /// event ID the server returned, as this device's in-room request to bob in the room, waiting for bob.
    @Test func sentInRoomRequestBecomesTheFlowOfItsEventId() async throws {
        // Arrange
        let harness = try await SendHarness.make()
        let bob = try UserId("@bob:example.org")
        let content = RoomMessageContent(
            body: "verify", kind: .keyVerificationRequest(InRoomVerificationRequest(fromDevice: try DeviceId("SENDDEVICE"), methods: [.sasV1], to: bob)))
        guard case .object(let object) = content.jsonValue() else {
            Issue.record("the request content is not an object")
            return
        }
        let request = SendRoomEventCommand(
            room: SendHarness.room, transaction: .generate(), lane: .verification(.request(to: bob)), eventType: try EventType("m.room.message"),
            content: object, kind: .verification)
        try await harness.submit(request)
        let reader = VerificationFlowReader(
            device: OwnDevice(user: SendHarness.me, device: try DeviceId("SENDDEVICE"), account: harness.schema.store.account))
        let event = try EventId("$\(request.transaction.rawValue)")

        // Act
        try await harness.runEngine(until: "the request's flow exists") {
            try await harness.read { snapshot throws(StoreFailure) in try reader.flow(FlowID(event: event), in: snapshot) } != nil
        }
        let flow = try await harness.read { snapshot throws(StoreFailure) in try reader.flow(FlowID(event: event), in: snapshot) }

        // Assert
        #expect(harness.server.puts.map(\.eventType) == ["m.room.message"])
        #expect(flow?.role == .initiator)
        #expect(flow?.peerUser == bob)
        #expect(flow?.transport == .inRoom(SendHarness.room))
        #expect(flow.map { if case .requested = $0.phase { true } else { false } } == true)
    }

    /// A flow event the server refuses for good never blocks the room's verification lane (C54, CR-W7-9): EI's flow
    /// ends `done(.failed(.notSent))` with the server's reason, the flow's next event still queued is discarded
    /// unsent, another flow's event behind them goes out, and no failed intent or row is left for a user who
    /// could neither see nor retry it: the only rows left are the request's and that event's, sent and awaiting
    /// their placed events.
    @Test func refusedFlowEventFailsItsFlowAndTheLaneMovesOn() async throws {
        // Arrange
        let harness = try await SendHarness.make()
        try await harness.createOlmAccount()
        let bob = try UserId("@bob:example.org")
        let request = try Self.request(to: bob)
        try await harness.submit(request)
        let reader = try Self.reader(harness)
        let flow = FlowID(event: try EventId("$\(request.transaction.rawValue)"))
        try await harness.runEngine(until: "the request's flow exists") {
            try await harness.read { snapshot throws(StoreFailure) in try reader.flow(flow, in: snapshot) } != nil
        }
        let transport = VerificationRoomSends(account: SendHarness.me, creator: IntentCreator(kinds: harness.kinds))
        let ours = try Self.flowContent(relatedTo: flow.rawValue)
        let other = try Self.flowContent(relatedTo: "$other")
        let room = SendHarness.room
        try await harness.write { txn throws(StoreFailure) in
            _ = try transport.send(.start, content: ours, to: bob, in: room, in: &txn)
            _ = try transport.send(.key, content: ours, to: bob, in: room, in: &txn)
            _ = try transport.send(.cancel, content: other, to: bob, in: room, in: &txn)
        }
        harness.server.refuse(1, with: .forbidden, status: 403)
        let failed = VerificationPhase.done(.failed(.notSent(.rejected(try ErrorCode("M_FORBIDDEN")))))

        // Act
        try await harness.runEngine(until: "the other flow's event goes out") {
            harness.server.puts.contains { $0.eventType == "m.key.verification.cancel" }
        }
        let phase = try await harness.read { snapshot throws(StoreFailure) in try reader.flow(flow, in: snapshot) }?.phase
        let phases = try await harness.read { snapshot throws(StoreFailure) in try snapshot.query(VerificationPhaseProbe.rows, NoBindings()) }
        let intents = try await harness.intents()

        // Assert
        #expect(harness.server.puts.map(\.eventType) == ["m.room.message", "m.key.verification.start", "m.key.verification.cancel"])
        #expect(phase == failed)
        #expect(phases == [OutgoingPhaseCodeProbe.sent, OutgoingPhaseCodeProbe.sent])
        #expect(intents.isEmpty)
    }

    /// A request that cannot go out (the user left the chat) is recorded as a failed flow with bob, so the user sees
    /// why nothing happened, and it leaves the verification lane: after a rejoin the next request goes out.
    @Test func requestIntoALeftChatFailsVisiblyAndTheNextRequestGoesOut() async throws {
        // Arrange
        let harness = try await SendHarness.make()
        let bob = try UserId("@bob:example.org")
        let reader = try Self.reader(harness)
        try await harness.write { txn throws(StoreFailure) in
            _ = try RoomStateIngest(account: SendHarness.me).applyOwnMembership(.left, room: SendHarness.room, in: &txn)
        }
        let first = try Self.request(to: bob)
        try await harness.submit(first)
        try await harness.runEngine(until: "the unsent request is recorded") {
            try await harness.read { snapshot throws(StoreFailure) in try reader.flows(in: snapshot) }.count == 1
        }
        try await harness.join(SendHarness.room)
        let second = try Self.request(to: bob)
        try await harness.submit(second)
        let secondFlow = FlowID(event: try EventId("$\(second.transaction.rawValue)"))

        // Act
        try await harness.runEngine(until: "the second request's flow exists") {
            try await harness.read { snapshot throws(StoreFailure) in try reader.flow(secondFlow, in: snapshot) } != nil
        }
        let flows = try await harness.read { snapshot throws(StoreFailure) in try reader.flows(in: snapshot) }
        let unsent = flows.first { $0.id != secondFlow }
        let firstRow = try await harness.outgoing(first.transaction)
        let failed = VerificationPhase.done(.failed(.notSent(.rejected(try ErrorCode("M_FORBIDDEN")))))

        // Assert
        #expect(harness.server.puts.map(\.transaction) == [second.transaction])
        #expect(flows.count == 2)
        #expect(unsent?.peerUser == bob)
        #expect(unsent?.transport == .inRoom(SendHarness.room))
        #expect(unsent?.phase == failed)
        #expect(firstRow == .noRow)
        #expect(try await harness.intents().isEmpty)
    }

    /// A direct chat with bob that the user is only invited to (bob invited them back after they left, and they
    /// never answered) is no chat to send a request into, since its send would wait for the own join forever
    /// (EI 1.24): though it is bob's direct chat for opening, the request creates a new one through `sync.openDM`
    /// and nothing is queued in the invite.
    @Test func requestToAUserWhoseOnlyDirectChatIsAnUnansweredInviteOpensANewOne() async throws {
        // Arrange
        let harness = try await SendHarness.make(projections: .relationsAndSummaries)
        let bob = try UserId("@bob:example.org")
        let invited = try RoomId("!invited:example.org")
        try await harness.join(invited, state: try Self.directChat(invited, with: bob))
        try await harness.setDirect(invited, user: bob)
        try await harness.invite(
            invited,
            stripped: [
                #"{"type":"m.room.member","state_key":"@me:example.org","sender":"@bob:example.org","content":{"membership":"invite","is_direct":true}}"#
            ])
        let transport = VerificationRoomSends(account: SendHarness.me, creator: IntentCreator(kinds: harness.kinds))
        let request = InRoomVerificationRequest(fromDevice: try DeviceId("SENDDEVICE"), methods: [.sasV1], to: bob)
        let opening = try await harness.read { snapshot throws(StoreFailure) in
            try DirectRooms.existing(with: bob, account: SendHarness.me, presence: .joinedOrInvited, in: snapshot)
        }

        // Act
        let outcome = try await harness.write { txn throws(StoreFailure) in try transport.request(request, to: bob, in: &txn) }
        let intents = try await harness.intents()
        let rows = try await harness.read { snapshot throws(StoreFailure) in try snapshot.query(VerificationSendProbe.rows, NoBindings()) }

        // Assert
        #expect(opening == .existing(invited))
        #expect(outcome == .queued)
        #expect(intents == ["sync.openDM:1"])
        #expect(rows.isEmpty)
    }

    /// A request to a user with no direct chat whose chat the server refuses to create (M_FORBIDDEN: the user does
    /// not exist, the invite is refused) never leaves the user waiting for a flow that cannot appear (E7,
    /// CR-W7-10): the failed `sync.openDM` is handed to EI, which records a failed flow with bob naming the chat
    /// that could not be created, nothing is sent, and no failed intent is left for a user who could neither see
    /// nor retry it.
    @Test func requestWhoseDirectChatCannotBeCreatedFailsVisibly() async throws {
        // Arrange
        let harness = try await SendHarness.make(projections: .relationsAndSummaries)
        let bob = try UserId("@bob:example.org")
        let reader = try Self.reader(harness)
        let transport = VerificationRoomSends(account: SendHarness.me, creator: IntentCreator(kinds: harness.kinds))
        let request = InRoomVerificationRequest(fromDevice: try DeviceId("SENDDEVICE"), methods: [.sasV1], to: bob)
        harness.server.refuseRoomCreations(with: .forbidden, status: 403)
        _ = try await harness.write { txn throws(StoreFailure) in try transport.request(request, to: bob, in: &txn) }
        let failed = VerificationPhase.done(.failed(.chatNotCreated(.rejected(try ErrorCode("M_FORBIDDEN")))))

        // Act
        try await harness.runEngine(until: "the unsent request is recorded") {
            try await harness.read { snapshot throws(StoreFailure) in try reader.flows(in: snapshot) }.count == 1
        }
        let flows = try await harness.read { snapshot throws(StoreFailure) in try reader.flows(in: snapshot) }
        let intents = try await harness.intents()

        // Assert
        #expect(harness.server.roomCreations == 1)
        #expect(harness.server.puts.isEmpty)
        #expect(flows.map(\.peerUser) == [bob])
        #expect(flows.first?.role == .initiator)
        #expect(flows.first?.phase == failed)
        #expect(intents.isEmpty)
    }

    /// A request to a user whose direct chat the user has joined is queued in that chat, on its verification lane.
    @Test func requestToAUserWithAJoinedDirectChatIsQueuedInIt() async throws {
        // Arrange
        let harness = try await SendHarness.make(projections: .relationsAndSummaries)
        let alice = try UserId("@alice:example.org")
        try await harness.setDirect(SendHarness.room, user: alice)
        let transport = VerificationRoomSends(account: SendHarness.me, creator: IntentCreator(kinds: harness.kinds))
        let request = InRoomVerificationRequest(fromDevice: try DeviceId("SENDDEVICE"), methods: [.sasV1], to: alice)

        // Act
        let outcome = try await harness.write { txn throws(StoreFailure) in try transport.request(request, to: alice, in: &txn) }
        let intents = try await harness.intents()
        let rows = try await harness.read { snapshot throws(StoreFailure) in try snapshot.query(VerificationSendProbe.rows, NoBindings()) }

        // Assert
        #expect(outcome == .queued)
        #expect(intents == ["sync.sendRoomEvent:1"])
        #expect(rows == [VerificationSendRow(kind: OutgoingKind.verification.rawValue, lane: LaneKey.verification(SendHarness.room).encoded)])
    }

    /// This device's in-room request to `user` as a send command on the room's verification lane.
    private static func request(to user: UserId) throws -> SendRoomEventCommand {
        let content = RoomMessageContent(
            body: "verify", kind: .keyVerificationRequest(InRoomVerificationRequest(fromDevice: try DeviceId("SENDDEVICE"), methods: [.sasV1], to: user)))
        guard case .object(let object) = content.jsonValue() else {
            throw SendHarnessError.malformed("the request content is not an object")
        }
        return SendRoomEventCommand(
            room: SendHarness.room, transaction: .generate(), lane: .verification(.request(to: user)), eventType: try EventType("m.room.message"),
            content: object, kind: .verification)
    }

    /// The state of a direct chat of the user with `user`, both joined.
    private static func directChat(_ room: RoomId, with user: UserId) throws -> [Decoded<TimelineEvent>] {
        try [
            RoomEvents.state("m.room.create", "", #"{"room_version":"11"}"#, id: "$create-dm", sender: user.rawValue, in: room),
            RoomEvents.state("m.room.member", user.rawValue, #"{"membership":"join"}"#, id: "$peer-dm", sender: user.rawValue, in: room),
            RoomEvents.state(
                "m.room.member", SendHarness.me.rawValue, #"{"membership":"join"}"#, id: "$me-dm", sender: SendHarness.me.rawValue, in: room),
        ]
    }

    /// The flow reader of the harness's device.
    private static func reader(_ harness: SendHarness) throws -> VerificationFlowReader {
        VerificationFlowReader(device: OwnDevice(user: SendHarness.me, device: try DeviceId("SENDDEVICE"), account: harness.schema.store.account))
    }

    /// The content of a flow event of the request `event`.
    private static func flowContent(relatedTo event: String) throws -> JSONValue {
        try JSONDocument.parse(
            Array(#"{"from_device":"SENDDEVICE","m.relates_to":{"rel_type":"m.reference","event_id":"\#(event)"}}"#.utf8)
        ).root.value()
    }

    /// The content of a `m.key.verification.ready` for the request `$request`.
    private static func readyContent() throws -> JSONValue {
        try JSONDocument.parse(
            Array(#"{"from_device":"SENDDEVICE","methods":["m.sas.v1"],"m.relates_to":{"rel_type":"m.reference","event_id":"$request"}}"#.utf8)
        ).root.value()
    }
}

/// The phase code of each `outgoing` row of kind `verification`, in queue order.
private enum VerificationPhaseProbe: StoreQuery {
    /// Every row.
    case rows

    /// No parameters.
    typealias Bindings = NoBindings
    /// One phase code.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString { "SELECT phase FROM outgoing WHERE kind = 11 ORDER BY lane_seq" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// The `outgoing.phase` codes the probes compare against (DC 12.3).
private enum OutgoingPhaseCodeProbe {
    /// Sent, awaiting placement.
    static let sent: Int64 = 5
}

/// The queued verification sends: each `outgoing` row of kind `verification` with its intent's lane.
private enum VerificationSendProbe: StoreQuery {
    /// Every row.
    case rows

    /// No parameters.
    typealias Bindings = NoBindings
    /// One row.
    typealias Row = VerificationSendRow

    /// The SQL.
    var sql: StaticString {
        "SELECT o.kind, i.lane FROM outgoing AS o JOIN intent AS i ON i.intent_id = o.intent_id WHERE o.kind = 11 ORDER BY o.lane_seq"
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// One queued verification send.
private struct VerificationSendRow: Sendable, Equatable, SQLRowDecodable {
    /// `outgoing.kind`.
    let kind: Int64
    /// `intent.lane`.
    let lane: String

    /// A row from its parts.
    init(kind: Int64, lane: String) {
        self.kind = kind
        self.lane = lane
    }

    /// Decodes `kind, lane`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        kind = try row.int64(0)
        lane = try row.text(1)
    }
}
