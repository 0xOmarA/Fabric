import FabricCore
import FabricE2EE
import FabricJSON
import FabricProtocol
import FabricStore
import FabricWork
import Synchronization

/// A send shaped like DC's room send as far as the trust policy goes (C69): one local step on its room's lane that
/// parks while a peer's identity change is unsettled and succeeds once it is settled, so a test sees a parked
/// intent leave its park only through what reopens it (EI 1.18's release), without encryption or a server.
struct GatedSendKind: IntentKind {
    /// `test.gatedSend`.
    static let id = IntentKindID("test.gatedSend")
    /// User-visible, as room sends are.
    static let profile = RetryProfile.userVisible
    /// The one step.
    static let initialStep = GatedSendStep.decide
    /// It parks on the user, as a policy-blocked send does.
    static let userParking = UserParking.mayPark
    /// Room lanes only.
    static let permittedLanes: Set<LaneKind> = [.room]
    /// One payload version.
    static let payloadVersions = DeclaredPayloadVersions.firstOnly

    /// Local.
    func placement(of step: GatedSendStep) -> StepPlacement {
        .local(.ordinary)
    }

    /// The room's lane.
    func lane(for payload: GatedSendPayload) -> Lane {
        .serial(.room(payload.room))
    }

    /// Parks with the payload's reason while a peer's identity changed without acknowledgement or verification,
    /// as `prepareShares` blocks a send; succeeds otherwise.
    func runLocal(_ step: GatedSendStep, _ payload: GatedSendPayload, in txn: inout WriteTransaction) throws(StoreFailure)
        -> StepResult<GatedSendStep, GatedSendPayload>
    {
        for peer in payload.peers {
            switch try TrustGraph.userIdentity(of: peer, in: txn) {
            case .changedUnacknowledged, .verifiedThenChanged: return .park(payload.reason)
            case .noIdentity, .pinned, .verified: continue
            }
        }
        return .succeeded
    }

    /// Never called: the kind has no remote step.
    func runRemote(_ step: GatedSendStep, _ payload: GatedSendPayload, trace: TraceID) async throws(RemoteFailure) {
        throw .classified(.localFault)
    }

    /// Never called: the kind has no remote step.
    func record(_ step: GatedSendStep, _ response: Void, _ payload: GatedSendPayload, in txn: inout WriteTransaction) throws(StoreFailure)
        -> StepResult<GatedSendStep, GatedSendPayload>
    {
        .succeeded
    }

    /// Every rejection is a failure.
    func interpret(_ rejection: ErrorCode, at step: GatedSendStep) -> RejectionMeaning {
        .failure
    }

    /// Nothing to read back.
    func verify(_ step: GatedSendStep, _ payload: GatedSendPayload, trace: TraceID) async -> VerificationOutcome<Void> {
        .indeterminate(.localFault)
    }

    /// Never observed.
    func isObserved(_ step: GatedSendStep, _ payload: GatedSendPayload, in snapshot: borrowing ReadTransaction) throws(StoreFailure)
        -> ObservationState
    {
        .notYet
    }

    /// Resent as committed (never reached).
    func resumption(of step: GatedSendStep) -> Resumption<GatedSendStep> {
        .resendCommittedBytes
    }
}

/// The steps of `GatedSendKind`.
enum GatedSendStep: String, IntentStep {
    /// Parks or succeeds by the peers' pins.
    case decide
}

/// The payload of `GatedSendKind`: the room, the peers whose pins gate it and the reason it parks with.
struct GatedSendPayload: IntentPayload {
    /// The room.
    let room: RoomId
    /// The peers whose unsettled identity change parks it.
    let peers: [UserId]
    /// The reason it parks with: `blockedByPolicy` as DC's send, or another reason the release must leave alone.
    let reason: ParkReason

    /// A payload from its parts.
    init(room: RoomId, peers: [UserId], reason: ParkReason) {
        self.room = room
        self.peers = peers
        self.reason = reason
    }

    /// Decodes `{room, peers, reason}`.
    init(json: JSONView) throws(JSONDecodingError) {
        room = try json.decode(RoomId.self, at: "room")
        peers = try json.member("peers").elements().map { element throws(JSONDecodingError) in try UserId(json: element) }
        reason = try ParkReason(json: try json.member("reason"))
    }

    /// Encodes `{room, peers, reason}`.
    func jsonValue() -> JSONValue {
        ["room": room.jsonValue(), "peers": .array(peers.map { $0.jsonValue() }), "reason": reason.jsonValue()]
    }
}

/// Room recipients a test sets per room, as EI's `RoomFactsSource`: a room without recipients set has an
/// incomplete member list. Only the recipients are read by the release under test; the rooms are unencrypted
/// with this account not joined for every other question.
final class RoomRecipientsBoard: RoomFactsSource {
    /// The joined members of each room set so far.
    private let members = Mutex<[RoomId: [UserId]]>([:])

    /// An empty board.
    init() {}

    /// Sets `room`'s joined members.
    func set(_ room: RoomId, joined: [UserId]) {
        members.withLock { $0[room] = joined }
    }

    /// Never seen.
    func encryption(of room: RoomId, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> RoomEncryptionFact {
        .unknown
    }

    /// Never seen.
    func encryption(of room: RoomId, in txn: borrowing WriteTransaction) throws(StoreFailure) -> RoomEncryptionFact {
        .unknown
    }

    /// The members set for `room`, or an incomplete list.
    func recipients(of room: RoomId, in txn: borrowing WriteTransaction) throws(StoreFailure) -> Knowledge<ShareRecipients> {
        guard let joined = members.withLock({ $0[room] }) else {
            return .unknown(.notYetLoaded)
        }
        return .known(ShareRecipients(joined: joined, invited: []))
    }

    /// Never seen.
    func historyVisibility(of room: RoomId, in txn: borrowing WriteTransaction) throws(StoreFailure) -> Knowledge<HistoryVisibility> {
        .unknown(.notYetLoaded)
    }

    /// Never seen.
    func ownMembership(of room: RoomId, in txn: borrowing WriteTransaction) throws(StoreFailure) -> Knowledge<OwnRoomMembership> {
        .unknown(.notYetLoaded)
    }
}

/// Inserting gated sends and reading their state.
enum GatedSends {
    /// Inserts a send into `room` gated by `peers`, parking with `reason`; returns its intent.
    static func insert(
        in room: RoomId, gatedBy peers: [UserId], parking reason: ParkReason, kinds: IntentKindRegistry, store: E2EEStore
    ) async throws -> IntentID {
        let id = IntentID.random()
        let creator = IntentCreator(kinds: kinds)
        let new = NewIntent<GatedSendKind>(
            id: id, payload: GatedSendPayload(room: room, peers: peers, reason: reason),
            key: IdempotencyKey(kind: GatedSendKind.id, naturalText: id.description), source: .internalWork, dependencies: [], trace: .random())
        try await store.write { txn throws(StoreFailure) in _ = try creator.insert(new, in: &txn) }
        return id
    }

    /// Runs the intent engine over `store` until `id` settles (parks, succeeds or fails), then stops it.
    static func settle(_ id: IntentID, kinds: IntentKindRegistry, store: E2EEStore) async throws -> IntentOutcome {
        let engine = IntentEngine(writer: store.writer, readers: store.readers, feed: store.feed, kinds: kinds, conditions: AlwaysOnline(), jitter: .none)
        let task = Task { try await engine.run() }
        defer { task.cancel() }
        let outcome = try await Deadline.await(.seconds(30), "the gated send settles") { await engine.handle(for: id).outcome() }
        task.cancel()
        _ = await task.result
        return outcome
    }

    /// Runs the intent engine until `id` settles when its row is pending (reopened, not yet run); a row that is
    /// parked or already gone is left as it is.
    static func runIfPending(_ id: IntentID, kinds: IntentKindRegistry, store: E2EEStore) async throws {
        guard try await state(of: id, in: store) == .pending else {
            return
        }
        _ = try await settle(id, kinds: kinds, store: store)
    }

    /// The state of `id`'s row: its `IntentState`, or `nil` once the row is gone (a succeeded intent is deleted).
    static func state(of id: IntentID, in store: E2EEStore) async throws -> IntentState? {
        try await store.read { snapshot throws(StoreFailure) -> IntentState? in
            guard case .found(let header) = try IntentRecords.header(of: id, in: snapshot) else {
                return nil
            }
            return header.state
        }
    }
}
