package import FabricCore
internal import FabricCrypto
internal import FabricJSON
package import FabricStore

/// The repository of `verification_flow` (EI 1.5, 1.24): one row per flow, keyed by its flow ID, with the
/// sealed machine state, the instant the flow began and its secrets, the keys fixed at the start, the deadline on
/// the homeserver clock and the result once terminal.
///
/// Every write marks `trust` at the own user's scope, which PN's ledger reads for its `verificationRequest`
/// alert and ES re-reads for the flow on screen (PN 1.7.3).
///
/// ```swift
/// switch try VerificationFlowStore.flow(id, own: own, in: txn) { case .found(let flow): ...; case .confirmedAbsent: ... }
/// try VerificationFlowStore.save(flow, own: own, in: &txn)
/// ```
package enum VerificationFlowStore {
    /// The flow with `id`.
    package static func flow<Source: TrustSource & ~Copyable>(_ id: FlowID, own: OwnDevice, in source: borrowing Source)
        throws(StoreFailure) -> FlowLookup
    {
        guard let row = try source.query(FlowRead.byID, id.rawValue).first else {
            return .confirmedAbsent
        }
        return .found(try decode(row, own: own, in: source))
    }

    /// The open flows whose deadline is at or before `instant`, oldest deadline first.
    package static func due<Source: TrustSource & ~Copyable>(at instant: ServerInstant, in source: borrowing Source)
        throws(StoreFailure) -> [FlowID]
    {
        try source.query(FlowDue.at, instant.milliseconds).compactMap { try? FlowID($0) }
    }

    /// The earliest deadline of an open flow strictly after `instant`, if any: what `VerificationDeadlines` sleeps
    /// until once every flow due at `instant` had its deadline applied. A flow whose deadline passed but whose
    /// phase waits for something else (a signature read-back) is not named again; its next phase change re-arms
    /// the timer through the `trust` mark every flow write makes.
    package static func nextDeadline<Source: TrustSource & ~Copyable>(after instant: ServerInstant, in source: borrowing Source)
        throws(StoreFailure) -> ServerInstant?
    {
        try source.query(FlowNextDeadline.after, instant.milliseconds).first.map(ServerInstant.init(milliseconds:))
    }

    /// Every flow, newest deadline first (readers list them; there are only ever a handful).
    package static func all<Source: TrustSource & ~Copyable>(own: OwnDevice, in source: borrowing Source) throws(StoreFailure)
        -> [StoredFlow]
    {
        var flows: [StoredFlow] = []
        for row in try source.query(FlowReadAll.all, NoBindings()) {
            flows.append(try decode(row, own: own, in: source))
        }
        return flows
    }

    /// The open flows with `peer`, the user `nid` names: the flows a change of that user's device list can concern,
    /// read without opening any other flow's sealed state.
    package static func open<Source: TrustSource & ~Copyable>(with peer: UserNid, own: OwnDevice, in source: borrowing Source)
        throws(StoreFailure) -> [StoredFlow]
    {
        var flows: [StoredFlow] = []
        for row in try source.query(FlowReadOpen.byPeer, peer) {
            flows.append(try decode(row, own: own, in: source))
        }
        return flows
    }

    /// Writes `flow` (insert or replace) and marks `trust` at `own`.
    package static func save(_ flow: StoredFlow, own: UserId, in txn: inout WriteTransaction) throws(StoreFailure) {
        let location = sealedLocation(of: flow.identity.id)
        var members = JSONObject()
        members["state"] = PhaseCoding.encode(flow.state)
        members["startedAt"] = .number(JSONNumber(flow.startedAt.milliseconds))
        if let room = flow.identity.transport.roomJSON {
            members["room"] = room
        }
        let json = JSONValue.object(members)
        let sealed = try CryptoStateCodec.seal(SealedFlow(json: json.encoded(), secrets: flow.secrets), at: location, in: txn)
        let peer = try txn.intern(flow.identity.peerUser)
        let outcome: Int64? = if case .done(let result) = flow.state.phase { result.code.rawValue } else { nil }
        let detail: [UInt8]? = if case .done(let result) = flow.state.phase { PhaseCoding.encode(result).encoded() } else { nil }
        try txn.execute(
            FlowWrite.upsert,
            Parameters(
                flow.identity.id.rawValue, flow.identity.transport.code, peer, flow.identity.peerDevice?.rawValue, flow.identity.role.rawValue,
                sealed, flow.identity.pinned.map { $0.jsonValue().encoded() } ?? JSONValue.object(JSONObject()).encoded(),
                flow.expiresAt.milliseconds, outcome, detail),
            effect: .changes([.trust: [.user(own)]]))
    }

    /// Deletes the flow `id` and marks `trust` at `own`: a placeholder for this device's own in-room request that
    /// expired before the request was recorded leaves nothing behind (EI 1.24).
    package static func delete(_ id: FlowID, own: UserId, in txn: inout WriteTransaction) throws(StoreFailure) {
        try txn.execute(FlowDelete.byID, id.rawValue, effect: .changes([.trust: [.user(own)]]))
    }

    /// Where a flow's sealed state lives.
    static func sealedLocation(of id: FlowID) -> SealedLocation {
        SealedLocation(table: "verification_flow", column: "phase", rowKey: RowKey.text(id.rawValue))
    }

    /// Decodes one row.
    private static func decode<Source: TrustSource & ~Copyable>(_ row: FlowRow, own: OwnDevice, in source: borrowing Source)
        throws(StoreFailure) -> StoredFlow
    {
        let location = sealedLocation(of: row.id)
        let sealed = try CryptoStateCodec.open(row.phase, as: SealedFlow.self, at: location, in: source)
        guard case .interned(let peerUser) = try source.identifierOfUser(row.peer) else {
            throw location.corrupt()
        }
        let pinned: PinnedKeys?
        do {
            let pinnedRoot = try JSONDocument.parse(row.pinned).root
            pinned = pinnedRoot.count == 0 ? nil : try PinnedKeys(json: pinnedRoot)
        } catch {
            throw location.corrupt()
        }
        do {
            let root = try JSONDocument.parse(sealed.json).root
            let transport: FlowTransport =
                switch row.transport {
                case 1: .toDevice
                case 2: .inRoom(try root.decode(RoomId.self, at: "room"))
                default: throw JSONDecodingError(.constraint(JSONConstraintViolation(rule: "e2ee.verification.transport")))
                }
            guard let role = FlowRole(rawValue: row.role) else {
                throw JSONDecodingError(.constraint(JSONConstraintViolation(rule: "e2ee.verification.role")))
            }
            let identity = FlowIdentity(id: row.id, transport: transport, role: role, peerUser: peerUser, peerDevice: row.peerDevice, pinned: pinned)
            let state = try PhaseCoding.decode(try root.member("state")) { agreement, theirKey in
                VerificationMachine.codes(agreement: agreement, theirKey: theirKey, identity: identity, ownUser: own.user, ownDevice: own.device,
                    secrets: sealed.secrets)
            }
            let expiresAt = ServerInstant(milliseconds: row.expiresAt)
            let startedAt =
                try root.decodeIfPresent(Int64.self, at: "startedAt").map(ServerInstant.init(milliseconds:))
                ?? expiresAt.advanced(by: .zero - VerificationService.flowLifetime)
            return StoredFlow(identity: identity, state: state, startedAt: startedAt, expiresAt: expiresAt, secrets: sealed.secrets)
        } catch {
            throw location.corrupt()
        }
    }
}

/// A flow as stored. Unloggable: it holds the flow's secrets.
package struct StoredFlow: Sendable, CustomReflectable {
    /// Its identity and fixed keys.
    package let identity: FlowIdentity
    /// Its machine state.
    package let state: VerificationFlowState
    /// When it began on the homeserver clock: the receipt of the request (or legacy start) for a responder, the
    /// recording of this device's request for an initiator. No flow before its signatures runs longer than 10 minutes
    /// from here (S9), however often it progresses. A row written before the instant was kept reads the 10 minutes
    /// before its deadline, the latest the flow can have progressed, so it never outlives its old idle rule.
    package let startedAt: ServerInstant
    /// Its deadline on the homeserver clock.
    package let expiresAt: ServerInstant
    /// Its secrets.
    package let secrets: FlowSecrets

    /// A flow from its parts.
    package init(identity: FlowIdentity, state: VerificationFlowState, startedAt: ServerInstant, expiresAt: ServerInstant, secrets: FlowSecrets) {
        self.identity = identity
        self.state = state
        self.startedAt = startedAt
        self.expiresAt = expiresAt
        self.secrets = secrets
    }

    /// An empty mirror: reflection shows only the type name (backbone 7.3).
    package var customMirror: Mirror { Mirror(self, children: []) }
}

/// What a transaction knows about one flow.
package enum FlowLookup: Sendable {
    /// The flow exists.
    case found(StoredFlow)
    /// No flow has this ID.
    case confirmedAbsent
}

/// The persisted forms of a transport.
extension FlowTransport {
    /// `verification_flow.transport`: 1 toDevice, 2 inRoom.
    var code: Int64 {
        switch self {
        case .toDevice: 1
        case .inRoom: 2
        }
    }

    /// The room of an in-room flow, kept in the sealed JSON.
    var roomJSON: JSONValue? {
        switch self {
        case .toDevice: nil
        case .inRoom(let room): room.jsonValue()
        }
    }
}

/// The user-ID lookup by integer the flow decoder needs from either transaction kind.
extension TrustSource where Self: ~Copyable {
    /// The user ID behind `nid`.
    func identifierOfUser(_ nid: UserNid) throws(StoreFailure) -> InternLookup<UserId> {
        guard let text = try query(UserTextRead.byNid, nid).first, let user = try? UserId(text) else {
            return .notInterned
        }
        return .interned(user)
    }
}

/// One `verification_flow` row.
private struct FlowRow: SQLRowDecodable, Sendable {
    /// `flow_id`.
    let id: FlowID
    /// `transport`.
    let transport: Int64
    /// `peer_user_nid`.
    let peer: UserNid
    /// `peer_device`.
    let peerDevice: DeviceId?
    /// `role`.
    let role: Int64
    /// `phase`.
    let phase: SealedBlob
    /// `pinned_keys`.
    let pinned: [UInt8]
    /// `expires_at`.
    let expiresAt: Int64

    /// Decodes the row.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        guard let id = try? FlowID(try row.text(0)) else {
            throw row.failure(0, .outOfRange)
        }
        self.id = id
        transport = try row.int64(1)
        let peerValue = try row.int64(2)
        guard let peer = try? UserNid(peerValue) else {
            throw row.failure(2, .outOfRange)
        }
        self.peer = peer
        do {
            peerDevice = try row.optionalText(3).map { text throws(IdentifierError) in try DeviceId(text) }
        } catch {
            throw row.failure(3, .outOfRange)
        }
        role = try row.int64(4)
        phase = try row.sealed(5)
        pinned = try row.blob(6)
        expiresAt = try row.int64(7)
    }
}

/// Reads one flow.
private enum FlowRead: StoreQuery {
    /// By flow ID.
    case byID

    /// The flow ID.
    typealias Bindings = String
    /// One row.
    typealias Row = FlowRow

    /// The SQL.
    var sql: StaticString {
        """
        SELECT flow_id, transport, peer_user_nid, peer_device, role, phase, pinned_keys, expires_at
        FROM verification_flow WHERE flow_id = ?
        """
    }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// Reads every flow.
private enum FlowReadAll: StoreQuery {
    /// Newest deadline first.
    case all

    /// No parameters.
    typealias Bindings = NoBindings
    /// One row.
    typealias Row = FlowRow

    /// The SQL.
    var sql: StaticString {
        """
        SELECT flow_id, transport, peer_user_nid, peer_device, role, phase, pinned_keys, expires_at
        FROM verification_flow ORDER BY expires_at DESC
        """
    }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// Reads the open flows with one peer user.
private enum FlowReadOpen: StoreQuery {
    /// By the peer user, in flow ID order.
    case byPeer

    /// The peer user.
    typealias Bindings = UserNid
    /// One row.
    typealias Row = FlowRow

    /// The SQL.
    var sql: StaticString {
        """
        SELECT flow_id, transport, peer_user_nid, peer_device, role, phase, pinned_keys, expires_at
        FROM verification_flow WHERE outcome IS NULL AND peer_user_nid = ? ORDER BY flow_id
        """
    }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// Open flows past their deadline.
private enum FlowDue: StoreQuery {
    /// At an instant.
    case at

    /// The instant in milliseconds.
    typealias Bindings = Int64
    /// The flow ID.
    typealias Row = String

    /// The SQL.
    var sql: StaticString { "SELECT flow_id FROM verification_flow WHERE outcome IS NULL AND expires_at <= ? ORDER BY expires_at" }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// The earliest open deadline after an instant.
private enum FlowNextDeadline: StoreQuery {
    /// The minimum after the bound instant.
    case after

    /// The instant in milliseconds.
    typealias Bindings = Int64
    /// The deadline in milliseconds.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString { "SELECT expires_at FROM verification_flow WHERE outcome IS NULL AND expires_at > ? ORDER BY expires_at LIMIT 1" }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// Deletes one flow.
private enum FlowDelete: StoreStatement {
    /// By flow ID.
    case byID

    /// The flow ID.
    typealias Bindings = String

    /// The SQL.
    var sql: StaticString { "DELETE FROM verification_flow WHERE flow_id = ?" }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// Upserts one flow.
private enum FlowWrite: StoreStatement {
    /// The upsert.
    case upsert

    /// Every column.
    typealias Bindings = Parameters<String, Int64, UserNid, String?, Int64, SealedBlob, [UInt8], Int64, Int64?, [UInt8]?>

    /// The SQL.
    var sql: StaticString {
        """
        INSERT INTO verification_flow
          (flow_id, transport, peer_user_nid, peer_device, role, phase, pinned_keys, expires_at, outcome, outcome_detail)
        VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10)
        ON CONFLICT (flow_id) DO UPDATE SET transport = ?2, peer_user_nid = ?3, peer_device = ?4, role = ?5, phase = ?6,
          pinned_keys = ?7, expires_at = ?8, outcome = ?9, outcome_detail = ?10
        """
    }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// The user ID text behind an integer.
private enum UserTextRead: StoreQuery {
    /// By integer.
    case byNid

    /// The integer.
    typealias Bindings = UserNid
    /// The user ID text.
    typealias Row = String

    /// The SQL.
    var sql: StaticString { "SELECT user_id FROM user_ref WHERE user_nid = ?" }

    /// `datacore`.
    var module: SchemaModuleID { .dataCore }
}
