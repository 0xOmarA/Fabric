import FabricCore
import FabricE2EE
import FabricProtocol
import FabricStore
import FabricSync
import FabricTestScratch
import FabricTestScratchTesting
import Testing

/// The sync batch hands in-room verification events to EI's flows (EI 1.24, CR-W7-4; DC 6.4 step 5g): an in-room
/// request addressed to the user becomes a responder flow under the request's event ID, and a later
/// `m.key.verification.*` event of the peer reaches that flow. The scripted server stands in for tuwunel; the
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
        let cancel =
            #"{"event_id":"$cancel","type":"m.key.verification.cancel","sender":"\#(Self.bob)","origin_server_ts":\#(Self.requestTime + 500),"content":{"code":"m.user","reason":"cancelled","m.relates_to":{"rel_type":"m.reference","event_id":"$request"}}}"#
        local.server.answer(since: nil, with: .body(SyntheticSync.response(nextBatch: "s1", joined: [first])))
        local.server.answer(since: "s1", with: .body(SyntheticSync.response(nextBatch: "s2", joined: [SyntheticSync.room(Self.room, state: [], timeline: [cancel])])))
        let reader = VerificationFlowReader(device: own)

        // Act
        try await local.sync { snapshot throws(StoreFailure) in try Self.token(in: snapshot) == "s2" }
        let flow = try await local.read { snapshot throws(StoreFailure) in try reader.flow(FlowID(event: try Self.event("$request")), in: snapshot) }

        // Assert
        #expect(flow?.phase == .done(.cancelled(by: .peer, code: .user)))
    }

    /// Bob's in-room request event to `to`.
    private static func request(_ id: String, to user: String) -> String {
        #"{"event_id":"\#(id)","type":"m.room.message","sender":"\#(bob)","origin_server_ts":\#(requestTime),"content":{"msgtype":"m.key.verification.request","body":"bob wants to verify","from_device":"BOBDEVICE","methods":["m.sas.v1"],"to":"\#(user)"}}"#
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
