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
/// events it displayed. A marked-unread command whose value the room's flag already has changes nothing either.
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

    /// The import for `account`, creating intents of `kinds` (which must register `PublishMarkerKind`).
    package init(account: UserId, kinds: IntentKindRegistry) {
        self.account = account
        creator = IntentCreator(kinds: kinds)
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
        _ kind: OwnReceiptKind, room: RoomId, event: EventId, thread: MarkerThread, command: ImportedCommandContext,
        in txn: inout WriteTransaction
    ) throws(StoreFailure) {
        guard let placed = try placedEvent(event, in: room, txn: txn), let scope = try MarkerScopes.scope(of: thread, in: txn) else {
            Log.sync.notice("receipt command ignored: the event is not placed in the room's main timeline")
            return
        }
        try receipt(kind, placed: placed, scope: scope, thread: thread, command: command, in: &txn)
    }

    /// Imports a receipt at an event known to be placed.
    func receipt(
        _ kind: OwnReceiptKind, placed: PlacedMarkerEvent, scope: ReceiptScope, thread: MarkerThread, command: ImportedCommandContext,
        in txn: inout WriteTransaction
    ) throws(StoreFailure) {
        try ReceiptOutbox.desire(OutboxKey(room: placed.roomNid, kind: kind.markerKind, scope: scope), event: placed.event, at: placed.key, in: &txn)
        try ReceiptIngest(account: account).echoOwnReceipt(kind, scope: scope, event: placed.event, room: placed.room, in: &txn)
        try ensureIntent(room: placed.room, target: .receipt(kind, thread), command: command, in: &txn)
    }

    /// Imports a fully-read marker at `event`.
    func fullyRead(room: RoomId, event: EventId, command: ImportedCommandContext, in txn: inout WriteTransaction) throws(StoreFailure) {
        guard let placed = try placedEvent(event, in: room, txn: txn) else {
            Log.sync.notice("fully-read command ignored: the event is not placed in the room's main timeline")
            return
        }
        try ReceiptOutbox.desire(OutboxKey(room: placed.roomNid, kind: .fullyRead, scope: .unthreaded), event: placed.event, at: placed.key, in: &txn)
        try ReceiptIngest(account: account).echoFullyRead(placed.event, room: room, in: &txn)
        try ensureIntent(room: room, target: .fullyRead, command: command, in: &txn)
    }

    /// Imports the marked-unread flag; a flag that already has the value changes nothing, so the reset the app
    /// submits each time the user opens a room (PN 1.11.3) writes account data only for a room marked unread.
    func markedUnread(room: RoomId, flag: MarkedUnread, command: ImportedCommandContext, in txn: inout WriteTransaction)
        throws(StoreFailure)
    {
        let nid = try txn.intern(room)
        guard try MarkedUnreadFlag.read(room: nid, in: txn) != flag else {
            return
        }
        try MarkedUnreadEcho.write(flag, room: room, nid: nid, in: &txn)
        try ensureIntent(room: room, target: .markedUnread, command: command, in: &txn)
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

    /// Inserts the publishing intent unless one is live for the marker.
    private func ensureIntent(room: RoomId, target: MarkerTarget, command: ImportedCommandContext, in txn: inout WriteTransaction)
        throws(StoreFailure)
    {
        let payload = PublishMarkerPayload(room: room, target: target, request: .notFrozen)
        _ = try creator.insert(NewIntent<PublishMarkerKind>(command: command, payload: payload, key: payload.key), in: &txn)
    }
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
        try markers.receipt(payload.receipt, room: payload.room, event: payload.event, thread: payload.thread, command: command.context, in: &txn)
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
            command.payload.receipt, placed: newest, scope: .unthreaded, thread: .unthreaded, command: command.context, in: &txn)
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
        try markers.fullyRead(room: command.payload.room, event: command.payload.event, command: command.context, in: &txn)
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
        try markers.markedUnread(room: command.payload.room, flag: command.payload.flag, command: command.context, in: &txn)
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
