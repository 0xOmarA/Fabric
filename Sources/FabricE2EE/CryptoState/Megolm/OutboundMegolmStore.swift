package import FabricCore
package import FabricCrypto
package import FabricStore

/// The repository of `outbound_megolm` (EI 1.5, 1.19): at most one outbound session per room, with its
/// sealed ratchet, its sealed index-0 session key for late shares, the rotation snapshot and its
/// retirement mark.
///
/// Creating a session and storing the successor of an encryption advance the custody watermark (EI 1.7);
/// marking a session retiring and discarding it produce no output and leave it alone. `retiring` is the only
/// state `encrypt` checks, so every rotation trigger, a boot-session change included, marks the row in the
/// transaction that observes it.
///
/// ```swift
/// guard case .found(let stored) = try OutboundMegolmStore.session(for: room, in: txn),
///       stored.retirement == .active else { throw EncryptFailure.sessionReplaced }
/// let encryption = try Megolm.encrypt(stored.state, payload)
/// let watermark = try OutboundMegolmStore.storeEncrypted(encryption.successor, room: room, in: &txn)
/// ```
package enum OutboundMegolmStore {
    /// The room's outbound session.
    package static func session<Source: CryptoStateSource & ~Copyable>(
        for room: RoomNid, in source: borrowing Source
    ) throws(StoreFailure) -> OutboundSessionLookup {
        guard let row = try source.query(OutboundByRoomQuery.read, room).first else {
            return .confirmedAbsent
        }
        let state = try CryptoStateCodec.open(
            row.state, as: MegolmOutboundState.self, at: stateLocation(of: room), in: source)
        let initialKey = try CryptoStateCodec.open(
            row.initialKey, as: MegolmSessionKey.self, at: initialKeyLocation(of: room), in: source)
        guard state.sessionId.value == row.sessionId else {
            throw stateLocation(of: room).corrupt()
        }
        return .found(
            StoredOutboundSession(
                room: room, state: state, initialKey: initialKey, createdAt: row.createdAt, messages: row.messages,
                rotation: row.rotation, retirement: row.retirement, sharedHistory: row.sharedHistory,
                rowVersion: row.rowVersion))
    }

    /// Stores a new outbound session for its room and advances the custody watermark; a room that still has
    /// a session is a constraint failure (the caller discards the replaced one first).
    package static func create(
        _ session: NewOutboundSession, in txn: inout WriteTransaction
    ) throws(StoreFailure) -> CustodyWatermark {
        let state = try CryptoStateCodec.seal(session.state, at: stateLocation(of: session.room), in: txn)
        let initialKey = try CryptoStateCodec.seal(session.initialKey, at: initialKeyLocation(of: session.room), in: txn)
        try txn.execute(
            OutboundInsert.insert,
            Parameters(
                session.room, session.state.sessionId.value, state, initialKey, session.createdAt.milliseconds,
                session.rotation.encoded, session.sharedHistory),
            effect: .bookkeeping)
        return try IdentityBindingStore.advanceWatermark(in: &txn)
    }

    /// Stores the successor of one encryption with the room's session, counts the message and advances the
    /// custody watermark; the ciphertext may leave the process only after this transaction commits and the
    /// mirror reached the returned watermark (E2, BB-A12). The session must be the room's active one.
    package static func storeEncrypted(
        _ successor: MegolmOutboundState, room: RoomNid, in txn: inout WriteTransaction
    ) throws(StoreFailure) -> CustodyWatermark {
        let current = try txn.query(OutboundRetirementQuery.read, Parameters(room, successor.sessionId.value))
        guard let row = current.first else {
            throw missingRow("outbound_megolm")
        }
        guard row.retirement == .active else {
            throw .constraint(
                ConstraintName(kind: .storeInvariant, detail: "e2ee.outbound_megolm session is retiring; encrypt refuses it"))
        }
        let state = try CryptoStateCodec.seal(successor, at: stateLocation(of: room), in: txn)
        try txn.execute(OutboundEncryptedUpdate.update, Parameters(state, room), effect: .bookkeeping)
        return try IdentityBindingStore.advanceWatermark(in: &txn)
    }

    /// Marks the room's session retiring: a rotation trigger fired, so `encrypt` refuses it and the next
    /// `prepareShares` replaces it (EI 1.19). A room without a session changes nothing.
    package static func markRetiring(room: RoomNid, in txn: inout WriteTransaction) throws(StoreFailure) {
        try txn.execute(RetiringUpdate.room, room, effect: .bookkeeping)
    }

    /// Marks every outbound session retiring, as the first transaction of a new boot session does (EI 1.7).
    package static func markAllRetiring(in txn: inout WriteTransaction) throws(StoreFailure) {
        try txn.execute(RetireAllUpdate.all, NoBindings(), effect: .bookkeeping)
    }

    /// Removes the room's session when `prepareShares` replaces it.
    package static func discard(room: RoomNid, in txn: inout WriteTransaction) throws(StoreFailure) {
        try txn.execute(OutboundDelete.delete, room, effect: .bookkeeping)
    }

    /// Where the sealed ratchet of the room's session lives.
    package static func stateLocation(of room: RoomNid) -> SealedLocation {
        SealedLocation(table: "outbound_megolm", column: "state", rowKey: RowKey.integer(room.value))
    }

    /// Where the sealed index-0 session key of the room's session lives.
    package static func initialKeyLocation(of room: RoomNid) -> SealedLocation {
        SealedLocation(table: "outbound_megolm", column: "initial_key", rowKey: RowKey.integer(room.value))
    }
}

/// What a transaction knows about a room's outbound session.
package enum OutboundSessionLookup: Sendable {
    /// The room has a session (active or retiring).
    case found(StoredOutboundSession)
    /// The room has no outbound session.
    case confirmedAbsent
}

/// A room's outbound session as stored. Unloggable: it holds the ratchet and the session key.
package struct StoredOutboundSession: Sendable, CustomReflectable {
    /// The room.
    package let room: RoomNid
    /// The ratchet at the next index; its session ID is the row's.
    package let state: MegolmOutboundState
    /// The signed session key at index 0.
    package let initialKey: MegolmSessionKey
    /// When the session was created, on the server's clock.
    package let createdAt: ServerInstant
    /// Messages encrypted so far.
    package let messages: Int64
    /// The rotation snapshot.
    package let rotation: RotationSettings
    /// Whether `encrypt` may still use it.
    package let retirement: SessionRetirement
    /// Whether its keys may be shared with later joiners.
    package let sharedHistory: SharedHistory
    /// The row version, +1 on every state write.
    package let rowVersion: RowVersion

    /// The session ID.
    package var sessionId: FabricCrypto.MegolmSessionId { state.sessionId }

    /// An empty mirror: reflection shows only the type name (backbone 7.3).
    package var customMirror: Mirror { Mirror(self, children: []) }
}

/// A new outbound session to store. Unloggable: it holds the ratchet and the session key.
package struct NewOutboundSession: Sendable, CustomReflectable {
    /// The room.
    package let room: RoomNid
    /// The fresh ratchet.
    package let state: MegolmOutboundState
    /// The signed session key at index 0 (`Megolm.sessionKey` of the fresh ratchet).
    package let initialKey: MegolmSessionKey
    /// The creation instant on the server's clock.
    package let createdAt: ServerInstant
    /// The rotation snapshot.
    package let rotation: RotationSettings
    /// Whether its keys may be shared with later joiners.
    package let sharedHistory: SharedHistory

    /// A session from its parts.
    package init(
        room: RoomNid, state: MegolmOutboundState, initialKey: MegolmSessionKey, createdAt: ServerInstant,
        rotation: RotationSettings, sharedHistory: SharedHistory
    ) {
        self.room = room
        self.state = state
        self.initialKey = initialKey
        self.createdAt = createdAt
        self.rotation = rotation
        self.sharedHistory = sharedHistory
    }

    /// An empty mirror: reflection shows only the type name (backbone 7.3).
    package var customMirror: Mirror { Mirror(self, children: []) }
}

/// One `outbound_megolm` row with its secrets still sealed.
private struct OutboundRow: SQLRowDecodable, Sendable {
    /// `session_id`.
    let sessionId: String
    /// `state`.
    let state: SealedBlob
    /// `initial_key`.
    let initialKey: SealedBlob
    /// `created_at`.
    let createdAt: ServerInstant
    /// `messages`.
    let messages: Int64
    /// `rotation`.
    let rotation: RotationSettings
    /// `retirement`.
    let retirement: SessionRetirement
    /// `shared_history`.
    let sharedHistory: SharedHistory
    /// `row_version`.
    let rowVersion: RowVersion

    /// Decodes `session_id, state, initial_key, created_at, messages, rotation, retirement, shared_history,
    /// row_version`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        sessionId = try row.text(0)
        state = try row.sealed(1)
        initialKey = try row.sealed(2)
        createdAt = ServerInstant(milliseconds: try row.int64(3))
        messages = try row.count(4)
        let rawRotation = try row.blob(5)
        do {
            rotation = try RotationSettings(encoded: rawRotation)
        } catch {
            throw row.failure(5, .outOfRange)
        }
        retirement = try row.code(SessionRetirement.self, 6)
        sharedHistory = try row.code(SharedHistory.self, 7)
        rowVersion = try row.rowVersion(8)
    }
}

/// One retirement code.
private struct RetirementRow: SQLRowDecodable, Sendable {
    /// `retirement`.
    let retirement: SessionRetirement

    /// Decodes the one column.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        retirement = try row.code(SessionRetirement.self, 0)
    }
}

/// Reads a room's session.
private enum OutboundByRoomQuery: StoreQuery {
    /// The read.
    case read

    /// The room.
    typealias Bindings = RoomNid
    /// The row.
    typealias Row = OutboundRow

    /// The SQL.
    var sql: StaticString {
        """
        SELECT session_id, state, initial_key, created_at, messages, rotation, retirement, shared_history, row_version
        FROM outbound_megolm WHERE room_nid = ?
        """
    }

    /// Runs per encrypted send.
    var heat: StatementHeat { .hot }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// Reads whether a room's session is the given one, and its retirement, without opening it.
private enum OutboundRetirementQuery: StoreQuery {
    /// The read.
    case read

    /// Room and session ID.
    typealias Bindings = Parameters<RoomNid, String>
    /// The retirement code.
    typealias Row = RetirementRow

    /// The SQL.
    var sql: StaticString { "SELECT retirement FROM outbound_megolm WHERE room_nid = ? AND session_id = ?" }

    /// Runs per encrypted send.
    var heat: StatementHeat { .hot }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// Inserts a session: no messages yet, active, row version 1.
private enum OutboundInsert: StoreStatement {
    /// The insert.
    case insert

    /// Room, session ID, sealed state, sealed initial key, creation instant, rotation bytes, shared history.
    typealias Bindings = Parameters<RoomNid, String, SealedBlob, SealedBlob, Int64, [UInt8], SharedHistory>

    /// The SQL.
    var sql: StaticString {
        """
        INSERT INTO outbound_megolm
          (room_nid, session_id, state, initial_key, created_at, messages, rotation, retirement, shared_history, row_version)
        VALUES (?, ?, ?, ?, ?, 0, ?, 1, ?, 1)
        """
    }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// Stores an encryption's successor and counts the message.
private enum OutboundEncryptedUpdate: StoreStatement {
    /// The update.
    case update

    /// Sealed state and room.
    typealias Bindings = Parameters<SealedBlob, RoomNid>

    /// The SQL.
    var sql: StaticString {
        "UPDATE outbound_megolm SET state = ?1, messages = messages + 1, row_version = row_version + 1 WHERE room_nid = ?2"
    }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// Marks one room's session retiring.
private enum RetiringUpdate: StoreStatement {
    /// The update.
    case room

    /// The room.
    typealias Bindings = RoomNid

    /// The SQL.
    var sql: StaticString { "UPDATE outbound_megolm SET retirement = 2 WHERE room_nid = ?" }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// Marks every session retiring.
private enum RetireAllUpdate: StoreStatement {
    /// The update.
    case all

    /// No parameters.
    typealias Bindings = NoBindings

    /// The SQL.
    var sql: StaticString { "UPDATE outbound_megolm SET retirement = 2" }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// Removes one room's session.
private enum OutboundDelete: StoreStatement {
    /// The delete.
    case delete

    /// The room.
    typealias Bindings = RoomNid

    /// The SQL.
    var sql: StaticString { "DELETE FROM outbound_megolm WHERE room_nid = ?" }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}
