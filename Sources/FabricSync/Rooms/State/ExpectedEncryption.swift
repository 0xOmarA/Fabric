package import FabricCore
package import FabricStore

/// The rooms the account expects encrypted before their `m.room.encryption` is seen (DC 9.4; sync version 11): a room
/// it created with the event in `initial_state`, a room it was invited to whose stripped state carried a valid one, and a
/// room whose encryption it turned on (`SetStateHandler`, from the transaction that queues the change; 2026-11-16: a call
/// started at once, on its own lane, and a message after an echo slower than the change's ten-second wait went out in
/// clear).
///
/// A server creates a room one event at a time: the creator's join comes before the `initial_state` events and the
/// invitations after them, and a sync answered in between shows the account joined to a room without
/// `m.room.encryption` and without the people it invited. Read as a complete snapshot, that confirmed the room
/// unencrypted, and a first message queued with the creation went out in clear (2026-11-15). So a room recorded here is
/// never confirmed unencrypted by any source (`RoomEncryptionStore.observe`), whatever a server sends later, and a
/// message into it waits (`SendGate`) until its encryption event is stored and, for a room the account created, until
/// every user the creation invited has a member event, so the first message's key is shared with them too.
///
/// "Complete" for a room the account created therefore means: its stored state holds the valid `m.room.encryption` the
/// creation asked for and a member event of every user it invited; a snapshot that lacks either is the server's view
/// of a creation still in progress, and it decides nothing about the room's encryption. The rows are never removed.
///
/// ```swift
/// try ExpectedEncryption.expect(room, nid: nid, source: .createdWithInitialState, invitees: [carol], in: &txn)
/// if let pending = try ExpectedEncryption.pending(room, in: txn) { ... }   // wait: .encryption or .invitees
/// ```
package enum ExpectedEncryption {
    /// Records that `room` is expected encrypted for `source` and, for a creation, the users it invited. A confirmation
    /// of absence a sync already wrote for the room (one answered while the server was still creating it) is forgotten:
    /// it described a creation in progress.
    package static func expect(
        _ room: RoomId, nid: RoomNid, source: ExpectedEncryptionSource, invitees: [UserId], in txn: inout WriteTransaction
    ) throws(StoreFailure) {
        let effect = StatementEffect.changes([.roomState: [.room(room)]])
        try txn.execute(ExpectationInsert.insert, Parameters(nid, source), effect: effect)
        for user in invitees {
            try txn.execute(InviteeInsert.insert, Parameters(nid, try txn.intern(user)), effect: effect)
        }
        if case .unencrypted = try RoomEncryptionStore.encryption(of: nid, in: txn) {
            try txn.execute(EncryptionDelete.byRoom, Parameters(nid), effect: effect)
        }
    }

    /// Whether the room is expected encrypted because the account turned its encryption on (`turnedOnHere`).
    package static func isTurnedOnHere<T: RoomStateQuerying & ~Copyable>(_ nid: RoomNid, in txn: borrowing T) throws(StoreFailure) -> Bool {
        (try txn.query(ExpectationQuery.byRoom, Parameters(nid))).first == ExpectedEncryptionSource.turnedOnHere.rawValue
    }

    /// Ends the hold of a room the account turned encryption on in, when the change will not be made: the server refused
    /// the person the right, or the person chose to keep the room unencrypted after the change failed (DC 9.4, Keep
    /// Unencrypted). The row goes, so the room's encryption is asked again and a confirmed absence lets later sends out
    /// in clear. A room expected encrypted for another reason (created or invited encrypted) keeps its row.
    package static func releaseTurnedOnHere(_ room: RoomId, nid: RoomNid, in txn: inout WriteTransaction) throws(StoreFailure) {
        guard try isTurnedOnHere(nid, in: txn) else {
            return
        }
        try txn.execute(ExpectationDelete.byRoom, Parameters(nid), effect: .changes([.roomState: [.room(room)]]))
    }

    /// Whether the room is expected encrypted.
    package static func isExpected<T: RoomStateQuerying & ~Copyable>(_ nid: RoomNid, in txn: borrowing T) throws(StoreFailure) -> Bool {
        !(try txn.query(ExpectationQuery.byRoom, Parameters(nid))).isEmpty
    }

    /// What an expected room still lacks before a message may be planned into it; nil when it is not expected or lacks
    /// nothing.
    package static func pending<T: RoomStateQuerying & ~Copyable>(_ room: RoomId, in txn: borrowing T) throws(StoreFailure) -> PendingEncryption? {
        guard case .interned(let nid) = try txn.lookup(room), try isExpected(nid, in: txn) else {
            return nil
        }
        guard case .encrypted = try RoomEncryptionStore.encryption(of: nid, in: txn) else {
            return .encryption
        }
        guard (try txn.query(MissingInviteeQuery.count, Parameters(nid))).first ?? 0 == 0 else {
            return .invitees
        }
        return nil
    }
}

/// What a room expected encrypted still lacks.
package enum PendingEncryption: Sendable, Equatable {
    /// Its valid `m.room.encryption` is not stored yet.
    case encryption
    /// A user its creation invited has no member event yet.
    case invitees
}

/// Records a room as expected encrypted; the first source stays.
private enum ExpectationInsert: StoreStatement {
    /// Inserts the row unless one exists.
    case insert

    /// Room and source.
    typealias Bindings = Parameters<RoomNid, ExpectedEncryptionSource>

    /// The SQL.
    var sql: StaticString { "INSERT INTO room_expected_encryption (room_nid, source) VALUES (?, ?) ON CONFLICT (room_nid) DO NOTHING" }
    /// The sync module.
    var module: SchemaModuleID { .sync }
}

/// Forgets a room's expectation (a change of its encryption refused or kept off).
private enum ExpectationDelete: StoreStatement {
    /// The room's row.
    case byRoom

    /// The room.
    typealias Bindings = Parameters<RoomNid>

    /// The SQL.
    var sql: StaticString { "DELETE FROM room_expected_encryption WHERE room_nid = ?" }
    /// The sync module.
    var module: SchemaModuleID { .sync }
}

/// Records a user a room's creation invited.
private enum InviteeInsert: StoreStatement {
    /// Inserts the row unless one exists.
    case insert

    /// Room and user.
    typealias Bindings = Parameters<RoomNid, UserNid>

    /// The SQL.
    var sql: StaticString { "INSERT INTO room_creation_invitee (room_nid, user_nid) VALUES (?, ?) ON CONFLICT DO NOTHING" }
    /// The sync module.
    var module: SchemaModuleID { .sync }
}

/// Whether a room is expected encrypted.
private enum ExpectationQuery: StoreQuery {
    /// By room.
    case byRoom

    /// The room.
    typealias Bindings = Parameters<RoomNid>
    /// The source code.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString { "SELECT source FROM room_expected_encryption WHERE room_nid = ?" }
    /// The sync module.
    var module: SchemaModuleID { .sync }
    /// Per send and per encryption observation.
    var heat: StatementHeat { .hot }
}

/// The users a room's creation invited who have no member event in the room yet.
private enum MissingInviteeQuery: StoreQuery {
    /// Counted.
    case count

    /// The room.
    typealias Bindings = Parameters<RoomNid>
    /// The count.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString {
        """
        SELECT count(*) FROM room_creation_invitee AS i
        WHERE i.room_nid = ?1 AND NOT EXISTS (SELECT 1 FROM room_member AS m WHERE m.room_nid = i.room_nid AND m.user_nid = i.user_nid)
        """
    }
    /// The sync module.
    var module: SchemaModuleID { .sync }
    /// Per send into an expected room.
    var heat: StatementHeat { .hot }
}
