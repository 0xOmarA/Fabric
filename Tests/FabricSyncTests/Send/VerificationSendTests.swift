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
