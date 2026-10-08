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

    /// The content of a `m.key.verification.ready` for the request `$request`.
    private static func readyContent() throws -> JSONValue {
        try JSONDocument.parse(
            Array(#"{"from_device":"SENDDEVICE","methods":["m.sas.v1"],"m.relates_to":{"rel_type":"m.reference","event_id":"$request"}}"#.utf8)
        ).root.value()
    }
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
