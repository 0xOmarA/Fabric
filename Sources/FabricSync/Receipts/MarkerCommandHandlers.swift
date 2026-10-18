package import FabricCore
package import FabricStore
package import FabricWork
internal import os

/// Imports the own-marker commands (DC 11.5 "Import", 5.6): each moves its outbox row forward (never back),
/// applies the local echo in the import transaction so counts drop at once, and ensures one live
/// `sync.publishMarker` intent per (room, marker), which always publishes the newest desired value.
///
/// A command naming an event that is not placed in the room's main sequence, or a thread the store has never
/// seen, changes nothing: the read position and the outbox are main-sequence keys, and the UI only marks
/// events it displayed. A marked-unread command whose value the account already holds changes nothing either, and an
/// unthreaded receipt that clears the room's marked-unread flag also publishes the reset.
///
/// A guest's markers are held locally (DC 9.10, `MarkerPublication.heldLocally`): the outbox and the echo move exactly
/// as for a member, so counts drop, the ledger withdraws and the positions survive a relaunch, but no publishing intent
/// is created, since receipts, read markers and account data are not on `guest_access.md`'s list. A guest has exactly
/// one device and nothing else writes its markers, so the held values stay coherent; an upgrade publishes them (DC 9.10).
///
/// ```swift
/// var handlers = CommandHandlerRegistry()
/// try MarkerImport(account: account, kinds: kinds).register(into: &handlers)
/// ```
package struct MarkerImport: Sendable {
    /// The account whose markers these are.
    let account: UserId
    /// Creates the publishing intents.
    let creator: IntentCreator
    /// Whether the markers are published.
    let publication: MarkerPublication

    /// A full account's import for `account`, creating intents of `kinds` (which must register `PublishMarkerKind`).
    package init(account: UserId, kinds: IntentKindRegistry) {
        self.init(account: account, kinds: kinds, publication: .published)
    }

    /// The import for `account` whose markers are published or held as `publication` says.
    package init(account: UserId, kinds: IntentKindRegistry, publication: MarkerPublication) {
        self.account = account
        creator = IntentCreator(kinds: kinds)
        self.publication = publication
    }

    /// Registers the four handlers.
    package func register(into registry: inout CommandHandlerRegistry) throws(CommandRegistrationError) {
        try registry.register(MarkReadHandler(markers: self))
        try registry.register(MarkRoomReadHandler(markers: self))
        try registry.register(SetFullyReadHandler(markers: self))
        try registry.register(SetMarkedUnreadHandler(markers: self))
    }

    /// Imports a receipt at `event` in `thread`.
    func receipt(
        _ kind: OwnReceiptKind, room: RoomId, event: EventId, thread: MarkerThread, source: MarkerSource,
        in txn: inout WriteTransaction
    ) throws(StoreFailure) {
        guard let placed = try placedEvent(event, in: room, txn: txn), let scope = try MarkerScopes.scope(of: thread, in: txn) else {
            Log.sync.notice("receipt command ignored: the event is not placed in the room's main timeline")
            return
        }
        try receipt(kind, placed: placed, scope: scope, thread: thread, source: source, in: &txn)
    }

    /// Imports a receipt at an event known to be placed. An unthreaded receipt whose echo clears the room's
    /// marked-unread flag (DC 11.3) also publishes the reset: the spec asks a client that marks a room read with a
    /// receipt to reset the flag at the same time, so the server and the user's other clients stop showing the room
    /// as marked unread (PN 1.11.3). The reset's intent publishes the cleared value, so the clear is no longer only
    /// local and opening the room before the server's echo adds nothing (`MarkedUnreadStanding`).
    func receipt(
        _ kind: OwnReceiptKind, placed: PlacedMarkerEvent, scope: ReceiptScope, thread: MarkerThread, source: MarkerSource,
        in txn: inout WriteTransaction
    ) throws(StoreFailure) {
        let markedBefore = try markedUnreadBeforeEcho(of: scope, room: placed.roomNid, in: txn)
        try ReceiptOutbox.desire(OutboxKey(room: placed.roomNid, kind: kind.markerKind, scope: scope), event: placed.event, at: placed.key, in: &txn)
        try ReceiptIngest(account: account).echoOwnReceipt(kind, scope: scope, event: placed.event, room: placed.room, in: &txn)
        try ensureIntent(room: placed.room, target: .receipt(kind, thread), source: source, in: &txn)
        if case .marked = markedBefore, try MarkedUnreadFlag.read(room: placed.roomNid, in: txn) == .no {
            try ensureResetIntent(room: placed.room, source: source, in: &txn)
            try MarkedUnreadEcho.settle(placed.roomNid, in: &txn)
        }
    }

    /// Whether the room was marked unread before a receipt's echo in `scope`; only an unthreaded receipt can
    /// clear the flag, so other scopes skip the read.
    private func markedUnreadBeforeEcho(of scope: ReceiptScope, room: RoomNid, in txn: borrowing WriteTransaction) throws(StoreFailure)
        -> FlagBeforeEcho
    {
        guard case .unthreaded = scope, try MarkedUnreadFlag.read(room: room, in: txn) == .yes else {
            return .notClearable
        }
        return .marked
    }

    /// Imports a fully-read marker at `event`.
    func fullyRead(room: RoomId, event: EventId, source: MarkerSource, in txn: inout WriteTransaction) throws(StoreFailure) {
        guard let placed = try placedEvent(event, in: room, txn: txn) else {
            Log.sync.notice("fully-read command ignored: the event is not placed in the room's main timeline")
            return
        }
        try ReceiptOutbox.desire(OutboxKey(room: placed.roomNid, kind: .fullyRead, scope: .unthreaded), event: placed.event, at: placed.key, in: &txn)
        try ReceiptIngest(account: account).echoFullyRead(placed.event, room: room, in: &txn)
        try ensureIntent(room: room, target: .fullyRead, source: source, in: &txn)
    }

    /// Imports the marked-unread flag; a flag the account already holds changes nothing, so the reset the app
    /// submits each time the user opens a room (PN 1.11.3) writes account data only for a room the server may still
    /// show as marked unread: one marked locally or on the server, or one an own unthreaded receipt cleared only
    /// locally (DC 11.3, `MarkedUnreadStanding`).
    func markedUnread(room: RoomId, flag: MarkedUnread, source: MarkerSource, in txn: inout WriteTransaction)
        throws(StoreFailure)
    {
        let nid = try txn.intern(room)
        if case .agreed(let held) = try MarkedUnreadStanding.read(room: nid, in: txn), held == flag {
            return
        }
        try MarkedUnreadEcho.write(flag, room: room, nid: nid, in: &txn)
        try ensureIntent(room: room, target: .markedUnread, source: source, in: &txn)
    }

    /// The newest event placed in the room's main sequence, of any type (U4).
    func newestEvent(in room: RoomId, txn: borrowing WriteTransaction) throws(StoreFailure) -> PlacedMarkerEvent? {
        guard case .interned(let roomNid) = try txn.lookup(room), let main = try txn.query(MainSequenceQuery.ofRoom, roomNid).first?.sequence,
            let newest = try txn.query(NewestMainEventQuery.ofSequence, main).first
        else {
            return nil
        }
        return PlacedMarkerEvent(room: room, roomNid: roomNid, event: newest.event, key: newest.key)
    }

    /// The event with its main-sequence key, when it is placed in the room's main sequence.
    private func placedEvent(_ event: EventId, in room: RoomId, txn: borrowing WriteTransaction) throws(StoreFailure) -> PlacedMarkerEvent? {
        guard case .interned(let roomNid) = try txn.lookup(room), case .interned(let reference) = try txn.lookup(event),
            let key = try ReceiptPlacement(room: roomNid, in: txn).key(of: reference.nid, in: txn)
        else {
            return nil
        }
        return PlacedMarkerEvent(room: room, roomNid: roomNid, event: reference.nid, key: key)
    }

    /// Inserts the publishing intent of the marked-unread reset a receipt command makes, unless one is live. The
    /// receipt's own intent holds the command's ID, so this one takes a fresh ID with the command's origin and trace.
    private func ensureResetIntent(room: RoomId, source: MarkerSource, in txn: inout WriteTransaction) throws(StoreFailure) {
        guard case .published = publication else {
            return
        }
        let payload = PublishMarkerPayload(room: room, target: .markedUnread, request: .notFrozen)
        _ = try creator.insert(
            NewIntent<PublishMarkerKind>(
                id: IntentID.random(), payload: payload, key: payload.key, source: source.intentSource, dependencies: [],
                trace: source.trace),
            in: &txn)
    }

    /// Inserts the publishing intent unless one is live for the marker.
    private func ensureIntent(room: RoomId, target: MarkerTarget, source: MarkerSource, in txn: inout WriteTransaction)
        throws(StoreFailure)
    {
        guard case .published = publication else {
            return
        }
        let payload = PublishMarkerPayload(room: room, target: target, request: .notFrozen)
        switch source {
        case .command(let command):
            _ = try creator.insert(NewIntent<PublishMarkerKind>(command: command, payload: payload, key: payload.key), in: &txn)
        case .carriedOver:
            _ = try creator.insert(
                NewIntent<PublishMarkerKind>(
                    id: IntentID.random(), payload: payload, key: payload.key, source: .internalWork, dependencies: [], trace: TraceID.random()),
                in: &txn)
        }
    }
}

/// Where a marker change comes from: the user's command, or a retired guest store's held value carried over
/// (`sync.carryHeld`, DC 9.10).
enum MarkerSource {
    /// An imported command.
    case command(ImportedCommandContext)
    /// The carry of a retired guest store.
    case carriedOver

    /// The intent's source.
    var intentSource: IntentSource {
        switch self {
        case .command(let command): .command(command.origin)
        case .carriedOver: .internalWork
        }
    }

    /// The intent's trace.
    var trace: TraceID {
        switch self {
        case .command(let command): command.trace
        case .carriedOver: TraceID.random()
        }
    }
}

/// Whether an account's own markers are published (DC 11.5, 9.10).
package enum MarkerPublication: Sendable, Equatable {
    /// Each import ensures `sync.publishMarker`: a full account.
    case published
    /// The outbox and the echo move and nothing is published: a guest.
    case heldLocally
}

/// Whether a receipt's echo can clear the room's marked-unread flag, read before the echo.
private enum FlagBeforeEcho {
    /// The receipt is unthreaded and the room is marked unread.
    case marked
    /// The receipt is threaded, or the room is not marked unread.
    case notClearable
}

/// An event a marker command names, placed in its room's main sequence.
struct PlacedMarkerEvent: Sendable, Equatable {
    /// The room.
    let room: RoomId
    /// Its integer.
    let roomNid: RoomNid
    /// The event.
    let event: EventNid
    /// Its main-sequence key.
    let key: OrderKey
}

/// Imports `MarkReadCommand`.
struct MarkReadHandler: CommandHandler {
    /// The payload.
    typealias Payload = MarkReadCommand
    /// The shared import.
    let markers: MarkerImport

    /// Imports the receipt.
    func handle(_ command: ImportedCommand<MarkReadCommand>, in txn: inout WriteTransaction) throws(StoreFailure) {
        let payload = command.payload
        try markers.receipt(payload.receipt, room: payload.room, event: payload.event, thread: payload.thread, source: .command(command.context), in: &txn)
    }
}

/// Imports `MarkRoomReadCommand`: an unthreaded receipt at the newest placed event.
struct MarkRoomReadHandler: CommandHandler {
    /// The payload.
    typealias Payload = MarkRoomReadCommand
    /// The shared import.
    let markers: MarkerImport

    /// Imports the receipt at the room's newest event.
    func handle(_ command: ImportedCommand<MarkRoomReadCommand>, in txn: inout WriteTransaction) throws(StoreFailure) {
        guard let newest = try markers.newestEvent(in: command.payload.room, txn: txn) else {
            return
        }
        try markers.receipt(
            command.payload.receipt, placed: newest, scope: .unthreaded, thread: .unthreaded, source: .command(command.context), in: &txn)
    }
}

/// Imports `SetFullyReadCommand`.
struct SetFullyReadHandler: CommandHandler {
    /// The payload.
    typealias Payload = SetFullyReadCommand
    /// The shared import.
    let markers: MarkerImport

    /// Imports the marker.
    func handle(_ command: ImportedCommand<SetFullyReadCommand>, in txn: inout WriteTransaction) throws(StoreFailure) {
        try markers.fullyRead(room: command.payload.room, event: command.payload.event, source: .command(command.context), in: &txn)
    }
}

/// Imports `SetMarkedUnreadCommand`.
struct SetMarkedUnreadHandler: CommandHandler {
    /// The payload.
    typealias Payload = SetMarkedUnreadCommand
    /// The shared import.
    let markers: MarkerImport

    /// Imports the flag.
    func handle(_ command: ImportedCommand<SetMarkedUnreadCommand>, in txn: inout WriteTransaction) throws(StoreFailure) {
        try markers.markedUnread(room: command.payload.room, flag: command.payload.flag, source: .command(command.context), in: &txn)
    }
}

/// Reads the newest event item of a sequence.
enum NewestMainEventQuery: StoreQuery {
    /// By sequence.
    case ofSequence

    /// The sequence.
    typealias Bindings = SequenceID
    /// The event and its key.
    typealias Row = NewestEventRow

    /// The SQL.
    var sql: StaticString {
        "SELECT event_nid, order_key FROM timeline_item WHERE sequence_id = ?1 AND kind = 1 ORDER BY order_key DESC LIMIT 1"
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// The newest event of a sequence.
struct NewestEventRow: Sendable, SQLRowDecodable {
    /// The event.
    let event: EventNid
    /// Its key.
    let key: OrderKey

    /// Decodes `event_nid, order_key`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        event = try row.eventNid(0)
        key = try row.orderKey(1)
    }
}
