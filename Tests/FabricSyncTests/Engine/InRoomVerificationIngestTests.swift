import FabricCore
import FabricE2EE
import FabricJSON
import FabricProtocol
import FabricStore
import FabricSync
import FabricTestScratch
import FabricTestScratchTesting
import Testing

/// The sync batch hands in-room verification events to EI's flows (EI 1.24, CR-W7-4; DC 6.4 step 5g): an in-room
/// request addressed to the user becomes a responder flow under the request's event ID, and a later
/// `m.key.verification.*` event of the peer reaches that flow; several in one batch reach EI in timeline order, a
/// re-delivered copy of an event already in main reaches it not again, and a bootstrap chunk's history reaches it
/// not at all. The scripted server stands in for tuwunel; the
/// encrypted path, with a nio peer, is `InRoomVerificationTests` in the integration suite.
@Suite(.scratchDirectory)
struct InRoomVerificationIngestTests {
    /// The room.
    static let room = "!verify:example.org"
    /// The peer.
    static let bob = "@bob:example.org"
    /// The request's `origin_server_ts`: one second before `FixedHomeserverClock`'s instant, inside the spec's
    /// ten-minute window.
    static let requestTime = 1_699_999_999_000

    /// Bob's in-room request addressed to the user, placed by a live response, creates one responder flow under the
    /// request's event ID, in the room, with bob's device as its peer and the phase `requested`.
    @Test func placedRequestAddressedToTheUserBecomesAResponderFlow() async throws {
        // Arrange
        let local = try await LocalEngine.make()
        let me = LocalEngine.me.rawValue
        let joined = SyntheticSync.room(
            Self.room, state: SyntheticSync.baseState(room: Self.room, creator: me, encrypted: false) + [SyntheticSync.ownJoin(of: Self.room, user: me)],
            timeline: [Self.request("$request", to: me)])
        local.server.answer(since: nil, with: .body(SyntheticSync.response(nextBatch: "s1", joined: [joined])))
        let reader = VerificationFlowReader(device: try Self.own(local))

        // Act
        try await local.sync { snapshot throws(StoreFailure) in try Self.token(in: snapshot) == "s1" }
        let flows = try await local.read { snapshot throws(StoreFailure) in try reader.flows(in: snapshot) }

        // Assert
        #expect(flows.map(\.id) == [FlowID(event: try EventId("$request"))])
        #expect(flows.map(\.role) == [.responder])
        #expect(flows.map(\.peerUser) == [try UserId(Self.bob)])
        #expect(flows.map(\.peerDevice) == [try DeviceId("BOBDEVICE")])
        #expect(flows.map(\.transport) == [.inRoom(try RoomId(Self.room))])
        #expect(flows.allSatisfy { if case .requested = $0.phase { true } else { false } })
    }

    /// Bob cancels his request with an in-room `m.key.verification.cancel` in the next response: the flow the request
    /// created ends cancelled by the peer with bob's code.
    @Test func peerCancelInALaterResponseEndsTheFlow() async throws {
        // Arrange
        let local = try await LocalEngine.make()
        let own = try Self.own(local)
        _ = try await SchemaFixture.write(local.writer) { txn throws(StoreFailure) in
            do {
                try OlmAccountStore.create(try DeviceIdentity.generate(for: own), in: &txn)
            } catch {
                throw .constraint(ConstraintName(kind: .storeInvariant, detail: "test account generation failed"))
            }
        }
        let me = LocalEngine.me.rawValue
        let first = SyntheticSync.room(
            Self.room, state: SyntheticSync.baseState(room: Self.room, creator: me, encrypted: false) + [SyntheticSync.ownJoin(of: Self.room, user: me)],
            timeline: [Self.request("$request", to: me)])
        local.server.answer(since: nil, with: .body(SyntheticSync.response(nextBatch: "s1", joined: [first])))
        local.server.answer(since: "s1", with: .body(SyntheticSync.response(nextBatch: "s2", joined: [SyntheticSync.room(Self.room, state: [], timeline: [Self.cancel("$cancel", of: "$request")])])))
        let reader = VerificationFlowReader(device: own)

        // Act
        try await local.sync { snapshot throws(StoreFailure) in try Self.token(in: snapshot) == "s2" }
        let flow = try await local.read { snapshot throws(StoreFailure) in try reader.flow(FlowID(event: try Self.event("$request")), in: snapshot) }

        // Assert
        #expect(flow?.phase == .done(.cancelled(by: .peer, code: .user)))
    }

    /// Bob's request and his cancel of it arrive in one live response, request first: EI takes them in timeline
    /// order, so the request creates the responder flow and the cancel then ends it. Handed over the other way round,
    /// the cancel would find no flow and park in an initiator placeholder that swallows the request.
    @Test func requestAndCancelInOneResponseReachEIInTimelineOrder() async throws {
        // Arrange
        let local = try await LocalEngine.make()
        let own = try Self.own(local)
        _ = try await SchemaFixture.write(local.writer) { txn throws(StoreFailure) in
            do {
                try OlmAccountStore.create(try DeviceIdentity.generate(for: own), in: &txn)
            } catch {
                throw .constraint(ConstraintName(kind: .storeInvariant, detail: "test account generation failed"))
            }
        }
        let me = LocalEngine.me.rawValue
        let joined = SyntheticSync.room(
            Self.room, state: SyntheticSync.baseState(room: Self.room, creator: me, encrypted: false) + [SyntheticSync.ownJoin(of: Self.room, user: me)],
            timeline: [Self.request("$request", to: me), Self.cancel("$cancel", of: "$request")])
        local.server.answer(since: nil, with: .body(SyntheticSync.response(nextBatch: "s1", joined: [joined])))
        let reader = VerificationFlowReader(device: own)

        // Act
        try await local.sync { snapshot throws(StoreFailure) in try Self.token(in: snapshot) == "s1" }
        let flow = try await local.read { snapshot throws(StoreFailure) in try reader.flow(FlowID(event: try Self.event("$request")), in: snapshot) }

        // Assert
        #expect(flow?.role == .responder)
        #expect(flow?.phase == .done(.cancelled(by: .peer, code: .user)))
    }

    /// Bob's in-room ready for a request of this device that is on its way and not recorded yet waits in an
    /// initiator placeholder. The next live response re-delivers that ready beside a new message, which this merge
    /// places in main: the ready is already in main, so it is not handed to EI again and the placeholder still holds
    /// it once. EI keeps no digest for a placeholder's buffered message, so a second hand-over would buffer it twice.
    @Test func readyRedeliveredBesideANewEventIsNotHandedToEIAgain() async throws {
        // Arrange
        let local = try await LocalEngine.make(room: OwnRequestOnItsWay())
        let own = try Self.own(local)
        _ = try await SchemaFixture.write(local.writer) { txn throws(StoreFailure) in
            do {
                try OlmAccountStore.create(try DeviceIdentity.generate(for: own), in: &txn)
            } catch {
                throw .constraint(ConstraintName(kind: .storeInvariant, detail: "test account generation failed"))
            }
        }
        let me = LocalEngine.me.rawValue
        let ready = Self.ready("$ready", of: "$ownRequest")
        let first = SyntheticSync.room(
            Self.room, state: SyntheticSync.baseState(room: Self.room, creator: me, encrypted: false) + [SyntheticSync.ownJoin(of: Self.room, user: me)],
            timeline: [ready])
        let later = SyntheticSync.message("$later", sender: Self.bob, body: "later", ts: Self.requestTime + 900)
        local.server.answer(since: nil, with: .body(SyntheticSync.response(nextBatch: "s1", joined: [first])))
        local.server.answer(since: "s1", with: .body(SyntheticSync.response(nextBatch: "s2", joined: [SyntheticSync.room(Self.room, state: [], timeline: [ready, later])])))
        let id = FlowID(event: try EventId("$ownRequest"))

        // Act
        try await local.sync { snapshot throws(StoreFailure) in try Self.token(in: snapshot) == "s2" }
        let held = try await local.read { snapshot throws(StoreFailure) in try Self.buffered(id, own: own, in: snapshot) }
        let laterPlaced = try await local.read { snapshot throws(StoreFailure) in try snapshot.query(MainPlacement.ofEvent, "$later").first ?? 0 }

        // Assert
        #expect(laterPlaced == 1)
        #expect(held.map(\.body.type) == [.ready])
    }

    /// A live response that lists bob's ready twice is read with one copy of it (the batch is de-duplicated by event
    /// ID before the merge), so EI takes it once: the placeholder that waits for this device's own request holds it
    /// once, not once per copy.
    @Test func readyListedTwiceInOneResponseIsHandedToEIOnce() async throws {
        // Arrange
        let local = try await LocalEngine.make(room: OwnRequestOnItsWay())
        let own = try Self.own(local)
        _ = try await SchemaFixture.write(local.writer) { txn throws(StoreFailure) in
            do {
                try OlmAccountStore.create(try DeviceIdentity.generate(for: own), in: &txn)
            } catch {
                throw .constraint(ConstraintName(kind: .storeInvariant, detail: "test account generation failed"))
            }
        }
        let me = LocalEngine.me.rawValue
        let ready = Self.ready("$ready", of: "$ownRequest")
        let joined = SyntheticSync.room(
            Self.room, state: SyntheticSync.baseState(room: Self.room, creator: me, encrypted: false) + [SyntheticSync.ownJoin(of: Self.room, user: me)],
            timeline: [ready, ready])
        local.server.answer(since: nil, with: .body(SyntheticSync.response(nextBatch: "s1", joined: [joined])))
        let id = FlowID(event: try EventId("$ownRequest"))

        // Act
        try await local.sync { snapshot throws(StoreFailure) in try Self.token(in: snapshot) == "s1" }
        let held = try await local.read { snapshot throws(StoreFailure) in try Self.buffered(id, own: own, in: snapshot) }

        // Assert
        #expect(held.map(\.body.type) == [.ready])
    }

    /// A bootstrap chunk whose timeline overlaps the main sequence places bob's request in main, but only the live
    /// stream hands events to EI: the chunk's history creates no flow.
    @Test func bootstrapChunkRequestPlacedInMainCreatesNoFlow() async throws {
        // Arrange
        let local = try await LocalEngine.make()
        let me = LocalEngine.me.rawValue
        let state = SyntheticSync.baseState(room: Self.room, creator: me, encrypted: false) + [SyntheticSync.ownJoin(of: Self.room, user: me)]
        let latest = SyntheticSync.message("$latest", sender: me, body: "latest", ts: Self.requestTime + 100)
        local.server.answer(since: nil, with: .body(SyntheticSync.response(nextBatch: "s1", joined: [SyntheticSync.room(Self.room, state: state, timeline: [latest])])))
        local.server.answer(since: "s1", with: .body(SyntheticSync.response(nextBatch: "s1")))
        try await local.sync { snapshot throws(StoreFailure) in try Self.token(in: snapshot) == "s1" }
        local.server.answerChunk(of: Self.room, with: SyntheticSync.room(Self.room, state: state, timeline: [Self.request("$request", to: me), latest]))
        let reader = VerificationFlowReader(device: try Self.own(local))

        // Act
        let report = try await BootstrapJob(parts: local.parts(), stop: SyncStopSwitch()).drain()
        let placed = try await local.read { snapshot throws(StoreFailure) in try snapshot.query(MainPlacement.ofEvent, "$request").first ?? 0 }
        let flows = try await local.read { snapshot throws(StoreFailure) in try reader.flows(in: snapshot) }

        // Assert
        #expect(report.rooms == 1)
        #expect(placed == 1)
        #expect(flows.isEmpty)
    }

    /// Bob's in-room request event to `to`.
    private static func request(_ id: String, to user: String) -> String {
        #"{"event_id":"\#(id)","type":"m.room.message","sender":"\#(bob)","origin_server_ts":\#(requestTime),"content":{"msgtype":"m.key.verification.request","body":"bob wants to verify","from_device":"BOBDEVICE","methods":["m.sas.v1"],"to":"\#(user)"}}"#
    }

    /// Bob's in-room cancel of the request `request`, half a second after it.
    private static func cancel(_ id: String, of request: String) -> String {
        #"{"event_id":"\#(id)","type":"m.key.verification.cancel","sender":"\#(bob)","origin_server_ts":\#(requestTime + 500),"content":{"code":"m.user","reason":"cancelled","m.relates_to":{"rel_type":"m.reference","event_id":"\#(request)"}}}"#
    }

    /// Bob's in-room ready for the request `request`, half a second after the request time.
    private static func ready(_ id: String, of request: String) -> String {
        #"{"event_id":"\#(id)","type":"m.key.verification.ready","sender":"\#(bob)","origin_server_ts":\#(requestTime + 500),"content":{"from_device":"BOBDEVICE","methods":["m.sas.v1"],"m.relates_to":{"rel_type":"m.reference","event_id":"\#(request)"}}}"#
    }

    /// The peer messages the placeholder flow `id` holds for this device's own request, or none when it is absent
    /// or no longer waits for that request.
    private static func buffered(_ id: FlowID, own: OwnDevice, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> [PeerMessage] {
        guard case .found(let flow) = try VerificationFlowStore.flow(id, own: own, in: snapshot), case .requested(let request) = flow.state.phase,
            case .awaitingOwnRequest = request.origin
        else {
            return []
        }
        return request.buffered
    }

    /// The engine's own device.
    private static func own(_ local: LocalEngine) throws -> OwnDevice {
        OwnDevice(user: LocalEngine.me, device: try DeviceId("LOCALDEVICE"), account: local.fixture.store.account)
    }

    /// An event ID inside a store closure.
    private static func event(_ text: String) throws(StoreFailure) -> EventId {
        do {
            return try EventId(text)
        } catch {
            throw .constraint(ConstraintName(kind: .storeInvariant, detail: "test event ID"))
        }
    }

    /// The stored stream token.
    private static func token(in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> String? {
        guard case .stored(let record) = try snapshot.streamPosition(), case .streaming(let token) = record.phase else {
            return nil
        }
        return token.rawValue
    }
}

/// Whether an event is placed in its room's main sequence: a bootstrap chunk's request must be in main for the test
/// to show that the delivery, not the merge, keeps it from EI.
private enum MainPlacement: StoreQuery {
    /// One event by its ID.
    case ofEvent

    /// The event ID.
    typealias Bindings = String
    /// The number of main items holding it.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString {
        """
        SELECT COUNT(*) FROM timeline_item AS ti JOIN timeline_sequence AS ts ON ts.sequence_id = ti.sequence_id
        JOIN event_ref AS er ON er.event_nid = ti.event_nid
        WHERE er.event_id = ?1 AND ts.role = 1
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// An in-room transport whose every request of this device is still on its way, so an in-room event for an unknown
/// flow waits in a placeholder (EI 1.24's fan-out race); it sends nothing.
private struct OwnRequestOnItsWay: VerificationRoomTransport {
    /// Queues nothing.
    func send(_ type: VerificationEventType, content: JSONValue, to peer: UserId, in room: RoomId, in txn: inout WriteTransaction)
        throws(StoreFailure) -> RoomTransportOutcome
    {
        .unavailable
    }

    /// Queues nothing.
    func request(_ request: InRoomVerificationRequest, to user: UserId, in txn: inout WriteTransaction) throws(StoreFailure) -> RoomTransportOutcome {
        .unavailable
    }

    /// A request to `user` is on its way in every room.
    func ownRequest(to user: UserId, in room: RoomId, in txn: borrowing WriteTransaction) throws(StoreFailure) -> OwnRequestSend {
        .unrecorded
    }
}
