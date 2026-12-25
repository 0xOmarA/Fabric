package import FabricCore
internal import FabricJSON
package import FabricStore

/// Reads of single intent rows for the engine, the control operations and other subsystems (DC and PN read an
/// intent's `IntentSource` to tell a notification reply from a UI send, backbone 4.3).
///
/// Every read reports a missing row as `IntentLookup.noRow`, never as an empty value (backbone 5.5).
package enum IntentRecords {
    /// Whether nothing of a frozen request of `id` can have left this Mac, in a snapshot (`IntentTransmission`): its row
    /// says `clear`. A row saying `armed` (a request on the wire now) or no row (one may have reached the server) answers
    /// false, as `IntentControl.cancel` reads them.
    package static func nothingLeft(_ id: IntentID, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> Bool {
        try IntentTransmission.state(of: id, in: snapshot) == .clear
    }

    package static func header<Store: ReadableTransaction & ~Copyable>(of id: IntentID, in store: borrowing Store) throws(StoreFailure)
        -> IntentLookup<IntentHeader>
    {
        IntentLookup(try store.query(IntentSQL.byID, id.bytes).first?.header)
    }

    /// The last failure and time of the act, read together for a pending send.
    /// Older records and completed intents may have no usable timestamp.
    package static func pendingSend(_ id: IntentID, in snapshot: borrowing ReadTransaction) throws(StoreFailure)
        -> (failure: FailureClassName?, since: ServerInstant?)
    {
        let record = try snapshot.query(pendingSendQuery, id.bytes).first
        return (record?.failure, record?.since)
    }

    /// Whether the act of the intent `id` was written by an older or another build (its bound's mark has no act instant,
    /// `IntentBoundMark.isWrittenInOlderVersion`, U-A-1): its held row says so.
    package static func writtenInOlderVersion(_ id: IntentID, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> Bool {
        try IntentBound.mark(of: id, in: snapshot)?.isWrittenInOlderVersion ?? false
    }

    /// Whether the command whose intent is `id` was imported, by its `imported_command` tombstone (backbone 4.2): the
    /// evidence the engine's own waits read for an intent without a row, since a succeeded row may be deleted in its
    /// recording transaction. The tombstone stays until the next import pass after the one that imported the command.
    package static func wasImported(_ id: IntentID, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> Bool {
        try (snapshot.query(WorkSQL.tombstoneCount, id.bytes).first ?? 0) > 0
    }

    /// The source of an intent, readable whatever the row's payload version.
    package static func source<Store: ReadableTransaction & ~Copyable>(of id: IntentID, in store: borrowing Store) throws(StoreFailure)
        -> IntentLookup<IntentSource>
    {
        guard let loaded = try load(id, in: store) else { return .noRow }
        return .found(loaded.source)
    }

    /// The decoded payload of an intent of `Kind` (repositories render queued items from it).
    package static func payload<Kind: IntentKind, Store: ReadableTransaction & ~Copyable>(
        of id: IntentID, as kind: Kind.Type, in store: borrowing Store
    ) throws(StoreFailure) -> IntentPayloadLookup<Kind.Payload> {
        guard let loaded = try load(id, in: store) else {
            return .noRow
        }
        guard loaded.header.kind == Kind.id else {
            return .otherKind(loaded.header.kind)
        }
        let readable = (try? PayloadVersionRange(Kind.payloadVersions))?.reads(loaded.header.payloadVersion) ?? false
        guard readable else {
            return .unreadableVersion(loaded.header.payloadVersion)
        }
        do {
            return .found(try Kind.decodePayload(loaded.state, version: loaded.header.payloadVersion))
        } catch {
            throw .corruptRow(RowLocation(module: WorkModule.id, column: "intent.payload", defect: .undecodableJSON))
        }
    }

    /// Where the intent of `header` stands in its lane in a snapshot. A serial lane runs only its head, the live row with
    /// the lowest position whatever its state (a parked or failed head blocks it, C54), and a row written later never
    /// moves ahead of one written before it, so a row that is `queued` now was never started (EI 1.34 "Account
    /// departure" reads it to know that a queued operation's request never left).
    package static func lanePlace(of header: IntentHeader, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> LanePlace {
        switch header.lane {
        case .independent:
            return .head
        case .serial(let text, let position):
            return try snapshot.query(IntentSQL.laneAhead, Parameters(text, position)).isEmpty ? .head : .queued
        }
    }

    /// The nonterminal intent holding this idempotency key, if any.
    package static func liveHolder<Store: ReadableTransaction & ~Copyable>(of key: IdempotencyKey, in store: borrowing Store) throws(StoreFailure) -> IntentID? {
        guard let bytes = try store.query(IntentSQL.keyHolder, key.bytes).first else {
            return nil
        }
        do {
            return try IntentID(bytes: bytes)
        } catch {
            throw .corruptRow(RowLocation(module: WorkModule.id, column: "intent_id", defect: .outOfRange))
        }
    }

    /// The record of an intent, unsealed; `nil` when no row exists.
    static func load<Store: ReadableTransaction & ~Copyable>(_ id: IntentID, in store: borrowing Store) throws(StoreFailure) -> LoadedIntent? {
        guard let record = try store.query(IntentSQL.byID, id.bytes).first else {
            return nil
        }
        let plaintext = try store.unseal(record.payload, column: WorkModule.payloadColumn, rowKey: id.bytes)
        let decoded = try envelope(plaintext)
        return LoadedIntent(header: record.header, source: decoded.source, state: decoded.state)
    }

    /// The envelope of unsealed bytes; bytes that do not decode are an unreadable row.
    private static func envelope(_ plaintext: [UInt8]) throws(StoreFailure) -> DecodedIntentEnvelope {
        do {
            return try IntentEnvelope.decode(plaintext)
        } catch {
            throw .corruptRow(RowLocation(module: WorkModule.id, column: "intent.payload", defect: .undecodableJSON))
        }
    }
}

/// A row read by identity: found, or certainly absent.
package enum IntentLookup<Value: Sendable>: Sendable {
    /// The row exists.
    case found(Value)
    /// No row with this identity exists in the snapshot.
    case noRow

    /// Wraps the result of a query that returns at most one row.
    init(_ value: Value?) {
        self = value.map(IntentLookup.found) ?? .noRow
    }
}

/// Where a live intent stands in its lane.
package enum LanePlace: Sendable, Equatable {
    /// No live row is ahead of it: it has no serial lane, or it heads its lane.
    case head
    /// A live row of its serial lane is ahead of it, so the engine has never started it.
    case queued
}

/// A typed payload read by identity.
package enum IntentPayloadLookup<Payload: IntentPayload>: Sendable, Equatable {
    /// The row exists and its payload decoded.
    case found(Payload)
    /// No row with this identity exists.
    case noRow
    /// The row belongs to another kind.
    case otherKind(IntentKindID)
    /// The row's payload version is one this build does not read (a newer build wrote it).
    case unreadableVersion(PayloadVersion)
}

/// Lookups of equatable values compare case by case.
extension IntentLookup: Equatable where Value: Equatable {}

/// An intent row with its envelope unsealed.
struct LoadedIntent: Sendable {
    /// The header columns.
    let header: IntentHeader
    /// Where the intent came from.
    let source: IntentSource
    /// The kind's payload, still to be decoded at `header.payloadVersion`.
    let state: JSONView
}

private struct PendingSendRow: SQLRowDecodable, Sendable {
    let failure: FailureClassName?
    let since: ServerInstant?

    init(row: borrowing RowCursor) throws(StoreFailure) {
        failure = try row.optionalText(0).flatMap(FailureClassName.init(rawValue:))
        let instant = try row.optionalInt64(1).map(ServerInstant.init(milliseconds:))
        since = instant == IntentBoundMark.unknownAct ? nil : instant
    }
}

/// The timeline's send state. The left join also keeps intents without a connectivity bound.
private let pendingSendQuery: some StoreQuery<[UInt8], PendingSendRow> = WorkModule.query(
    "SELECT i.last_failure, b.since_ms FROM intent i LEFT JOIN intent_bound b ON i.intent_id = b.intent_id WHERE i.intent_id = ?"
)
