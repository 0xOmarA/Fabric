package import FabricCore
internal import FabricSQLite

extension WriteTransaction {
    /// The room's integer, interning the room ID inside this transaction if the store does not hold it yet.
    ///
    /// Interning is bookkeeping: no projection reads the `*_ref` tables as an input, so it records no dirty
    /// mark, and a known ID costs one indexed read and writes nothing (C28: writes proportional to the delta).
    package func intern(_ room: RoomId) throws(StoreFailure) -> RoomNid {
        try Interning.intern(room, lookup: .room, insert: .room, on: connection)
    }

    /// The user's integer, interning the user ID inside this transaction if needed.
    package func intern(_ user: UserId) throws(StoreFailure) -> UserNid {
        try Interning.intern(user, lookup: .user, insert: .user, on: connection)
    }

    /// The event's integer and container room, interning the event ID with `room` as its container if needed.
    ///
    /// An event already interned keeps its first container (DC 6.4); the returned `container` is that room.
    package func intern(_ event: EventId, receivedIn room: RoomNid) throws(StoreFailure) -> EventReference {
        try Interning.intern(event, receivedIn: room, on: connection)
    }

    /// Whether the room ID is interned, as this transaction sees it.
    package func lookup(_ room: RoomId) throws(StoreFailure) -> InternLookup<RoomNid> {
        try Interning.lookup(room, .room, as: InternedRoom.self, on: connection)
    }

    /// Whether the user ID is interned, as this transaction sees it.
    package func lookup(_ user: UserId) throws(StoreFailure) -> InternLookup<UserNid> {
        try Interning.lookup(user, .user, as: InternedUser.self, on: connection)
    }

    /// Whether the event ID is interned, with its container room, as this transaction sees it.
    package func lookup(_ event: EventId) throws(StoreFailure) -> InternLookup<EventReference> {
        try Interning.lookup(event, on: connection)
    }

    /// The room ID behind an integer, as this transaction sees it.
    package func identifier(of room: RoomNid) throws(StoreFailure) -> InternLookup<RoomId> {
        try Interning.identifier(of: room, .room, on: connection)
    }

    /// The user ID behind an integer, as this transaction sees it.
    package func identifier(of user: UserNid) throws(StoreFailure) -> InternLookup<UserId> {
        try Interning.identifier(of: user, .user, on: connection)
    }

    /// The event ID behind an integer, as this transaction sees it.
    package func identifier(of event: EventNid) throws(StoreFailure) -> InternLookup<EventId> {
        try Interning.identifier(of: event, .event, on: connection)
    }

    /// Deletes the `event_ref` row of an evicted event that no kept row references any more (DC 16, attack
    /// R2-PERFORMANCE-07); a later page that brings the event back interns it again under a new integer. The row
    /// holding the greatest integer stays, so no integer is ever handed out twice (`InternEventReleaseStatement`).
    /// The caller has checked the references; interning is bookkeeping, so the deletion marks nothing.
    package mutating func releaseEventReference(_ event: EventNid) throws(StoreFailure) {
        try execute(InternEventReleaseStatement.event, InternedRowID(value: event.value), effect: .bookkeeping)
    }
}

extension ReadTransaction {
    /// Whether the room ID is interned in this snapshot.
    package func lookup(_ room: RoomId) throws(StoreFailure) -> InternLookup<RoomNid> {
        try counted(rows: \.rowsRead) { connection throws(StoreFailure) in try Interning.lookup(room, .room, as: InternedRoom.self, on: connection) }
    }

    /// Whether the user ID is interned in this snapshot.
    package func lookup(_ user: UserId) throws(StoreFailure) -> InternLookup<UserNid> {
        try counted(rows: \.rowsRead) { connection throws(StoreFailure) in try Interning.lookup(user, .user, as: InternedUser.self, on: connection) }
    }

    /// Whether the event ID is interned in this snapshot, with its container room.
    package func lookup(_ event: EventId) throws(StoreFailure) -> InternLookup<EventReference> {
        try counted(rows: \.rowsRead) { connection throws(StoreFailure) in try Interning.lookup(event, on: connection) }
    }

    /// The room ID behind an integer in this snapshot.
    package func identifier(of room: RoomNid) throws(StoreFailure) -> InternLookup<RoomId> {
        try counted(rows: \.rowsRead) { connection throws(StoreFailure) in try Interning.identifier(of: room, .room, on: connection) }
    }

    /// The user ID behind an integer in this snapshot.
    package func identifier(of user: UserNid) throws(StoreFailure) -> InternLookup<UserId> {
        try counted(rows: \.rowsRead) { connection throws(StoreFailure) in try Interning.identifier(of: user, .user, on: connection) }
    }

    /// The event ID behind an integer in this snapshot.
    package func identifier(of event: EventNid) throws(StoreFailure) -> InternLookup<EventId> {
        try counted(rows: \.rowsRead) { connection throws(StoreFailure) in try Interning.identifier(of: event, .event, on: connection) }
    }
}

/// The one implementation of interning over the `*_ref` tables, shared by write and read transactions.
///
/// An insert reads the new integer from the connection's last inserted rowid rather than with `RETURNING`, which
/// would give every interning insert a statement journal (`InternInsertStatement`).
private enum Interning {
    /// Looks the identifier up and inserts it only when absent, so a known identifier writes no page.
    static func intern<Kind: InternedKind>(
        _ identifier: Kind.Identifier, lookup query: InternLookupQuery, insert: InternInsertStatement,
        on connection: SQLiteConnection
    ) throws(StoreFailure) -> InternedID<Kind> {
        if case .interned(let nid) = try lookup(identifier, query, as: Kind.self, on: connection) {
            return nid
        }
        return try decoded(StatementRunner.insert(insert, identifier.rawValue, on: connection), column: "\(Kind.label)_nid")
    }

    /// Looks the event up and inserts it with its container only when absent.
    static func intern(_ event: EventId, receivedIn room: RoomNid, on connection: SQLiteConnection)
        throws(StoreFailure) -> EventReference
    {
        if case .interned(let reference) = try lookup(event, on: connection) {
            return reference
        }
        let nid: EventNid = try decoded(
            StatementRunner.insert(InternEventInsertStatement.event, Parameters(event.rawValue, room), on: connection),
            column: "event_nid")
        return EventReference(nid: nid, container: room)
    }

    /// The integer of a room or user ID of `Kind`, if interned.
    static func lookup<Kind: InternedKind>(
        _ identifier: Kind.Identifier, _ query: InternLookupQuery, as kind: Kind.Type, on connection: SQLiteConnection
    ) throws(StoreFailure) -> InternLookup<InternedID<Kind>> {
        switch try StatementRunner.rows(query, identifier.rawValue, on: connection).first {
        case .some(let raw): .interned(try decoded(raw, column: query.column))
        case .none: .notInterned
        }
    }

    /// The integer and container of an event ID, if interned.
    static func lookup(_ event: EventId, on connection: SQLiteConnection) throws(StoreFailure)
        -> InternLookup<EventReference>
    {
        switch try StatementRunner.rows(InternEventLookupQuery.event, event.rawValue, on: connection).first {
        case .some(let reference): .interned(reference)
        case .none: .notInterned
        }
    }

    /// The identifier behind an integer, if interned; stored text that is no longer a valid identifier is
    /// `corruptRow(.outOfRange)`, never read as absent.
    static func identifier<Kind: InternedKind>(
        of nid: InternedID<Kind>, _ query: InternReverseQuery, on connection: SQLiteConnection
    ) throws(StoreFailure) -> InternLookup<Kind.Identifier> where Kind.Identifier: InternedText {
        guard let text = try StatementRunner.rows(query, InternedRowID(value: nid.value), on: connection).first else {
            return .notInterned
        }
        do {
            return .interned(try Kind.Identifier(storedText: text))
        } catch {
            throw .corruptRow(RowLocation(module: .dataCore, column: query.column, defect: .outOfRange))
        }
    }

    /// Validates a stored rowid.
    private static func decoded<Kind: InternedKind>(_ raw: Int64, column: String) throws(StoreFailure)
        -> InternedID<Kind>
    {
        do {
            return try InternedID(raw)
        } catch {
            throw .corruptRow(RowLocation(module: .dataCore, column: column, defect: .outOfRange))
        }
    }
}

/// Identifiers rebuilt from the text a `*_ref` table stores.
protocol InternedText {
    /// Validates stored text with the lenient constructor used for received data.
    init(storedText: String) throws(IdentifierError)
}

/// Room IDs rebuild from `room_ref.room_id`.
extension RoomId: InternedText {
    /// The lenient room ID constructor.
    init(storedText: String) throws(IdentifierError) {
        try self.init(storedText)
    }
}

/// User IDs rebuild from `user_ref.user_id`.
extension UserId: InternedText {
    /// The lenient user ID constructor.
    init(storedText: String) throws(IdentifierError) {
        try self.init(storedText)
    }
}

/// Event IDs rebuild from `event_ref.event_id`.
extension EventId: InternedText {
    /// The lenient event ID constructor.
    init(storedText: String) throws(IdentifierError) {
        try self.init(storedText)
    }
}
