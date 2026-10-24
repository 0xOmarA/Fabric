internal import FabricCore
internal import FabricJSON
internal import FabricProtocol
package import FabricStore
package import FabricWork
internal import os

/// What an upgraded guest held on the Mac, published by the member owner's first transaction after the access change
/// (DC 9.10 "Upgrade", EI 1.36 step 6): `sync.publishMarker` ensured for every `receipt_outbox` row whose desired
/// position is ahead of what was sent and for every room whose stored `m.marked_unread` is true (a guest's server holds
/// no such document), and an `m.direct` edit queued for every `direct_held` row, which is then deleted. Each publication
/// goes through the normal kind, so the newest value per key is sent once.
///
/// ```swift
/// try HeldStatePublication(kinds: kinds).publish(in: &txn)
/// ```
package struct HeldStatePublication: Sendable {
    /// Creates the marker intents.
    private let creator: IntentCreator
    /// Queues the `m.direct` edits.
    private let documents: SharedDocumentImport

    /// A publication creating intents of `kinds` (which must register `PublishMarkerKind` and the shared-document kinds).
    package init(kinds: IntentKindRegistry) {
        creator = IntentCreator(kinds: kinds)
        documents = SharedDocumentImport(kinds: kinds)
    }

    /// Publishes everything held; returns how many publications it queued.
    @discardableResult
    package func publish(in txn: inout WriteTransaction) throws(StoreFailure) -> Int {
        var queued = 0
        for row in try txn.query(HeldOutboxQuery.ahead, NoBindings()) {
            guard case .interned(let room) = try txn.identifier(of: row.room), let target = try Self.target(of: row, in: txn) else {
                continue
            }
            try ensure(room: room, target: target, in: &txn)
            queued += 1
        }
        for raw in try txn.query(MarkedUnreadRoomsQuery.all, NoBindings()) {
            guard let room = try? RoomNid(raw.room), case .interned(let id) = try txn.identifier(of: room),
                let root = try? JSONDocument.parse(raw.content).root, (try? MarkedUnreadContent(json: root))?.unread == true
            else {
                continue
            }
            try ensure(room: id, target: .markedUnread, in: &txn)
            queued += 1
        }
        for held in try HeldDirectChats.all(in: txn) {
            guard case .interned(let room) = try txn.identifier(of: held.room), case .interned(let inviter) = try txn.identifier(of: held.inviter),
                let edit = try? KeyedDocumentEdit(.direct(.add(inviter, room)))
            else {
                continue
            }
            _ = try documents.enqueue(edit, intent: NewEditIntent(id: IntentID.random(), source: .internalWork, trace: TraceID.random()), in: &txn)
            try HeldDirectChats.release(room: held.room, roomId: room, in: &txn)
            queued += 1
        }
        Log.sync.notice("the upgraded guest's held state is published: \(queued, privacy: .public) publications")
        return queued
    }

    /// Inserts the publishing intent of `target` in `room` unless one is live.
    private func ensure(room: RoomId, target: MarkerTarget, in txn: inout WriteTransaction) throws(StoreFailure) {
        let payload = PublishMarkerPayload(room: room, target: target, request: .notFrozen)
        _ = try creator.insert(
            NewIntent<PublishMarkerKind>(
                id: IntentID.random(), payload: payload, key: payload.key, source: .internalWork, dependencies: [], trace: TraceID.random()),
            in: &txn)
    }

    /// The marker an outbox row stands for.
    private static func target(of row: HeldOutboxRow, in txn: borrowing WriteTransaction) throws(StoreFailure) -> MarkerTarget? {
        let thread: MarkerThread
        switch row.thread {
        case .unthreaded: thread = .unthreaded
        case .main: thread = .main
        case .thread:
            guard let root = try? EventNid(row.threadRoot), case .interned(let event) = try txn.identifier(of: root) else {
                return nil
            }
            thread = .thread(root: event)
        }
        switch row.kind {
        case .read: return .receipt(.read, thread)
        case .readPrivate: return .receipt(.readPrivate, thread)
        case .fullyRead: return .fullyRead
        }
    }
}

/// One outbox row whose desired position is ahead of what was sent.
private struct HeldOutboxRow: Sendable, SQLRowDecodable {
    /// The room.
    let room: RoomNid
    /// The marker kind.
    let kind: OwnMarkerKind
    /// The thread kind.
    let thread: FabricStore.ReceiptThread
    /// The thread root's integer, `-1` unless `thread` is a thread.
    let threadRoot: Int64

    /// Decodes `room_nid, kind, thread, thread_root_nid`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        do {
            room = try RoomNid(try row.int64(0))
        } catch {
            throw row.failure(0, .outOfRange)
        }
        kind = try row.code(OwnMarkerKind.self, 1)
        thread = try row.code(FabricStore.ReceiptThread.self, 2)
        threadRoot = try row.int64(3)
    }
}

/// The outbox rows ahead of what was sent.
private enum HeldOutboxQuery: StoreQuery {
    /// Every such row.
    case ahead

    /// No parameters.
    typealias Bindings = NoBindings
    /// One row.
    typealias Row = HeldOutboxRow

    /// The SQL; a guest's outbox holds a handful of rows.
    var sql: StaticString {
        "SELECT room_nid, kind, thread, thread_root_nid FROM receipt_outbox WHERE sent_key IS NULL OR desired_key > sent_key"
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// One room's `m.marked_unread` document.
private struct MarkedUnreadRow: Sendable, SQLRowDecodable {
    /// The room's integer.
    let room: Int64
    /// The document's bytes.
    let content: [UInt8]

    /// Decodes `room_nid, content`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        room = try row.int64(0)
        content = try row.blob(1)
    }
}

/// The rooms' `m.marked_unread` documents.
private enum MarkedUnreadRoomsQuery: StoreQuery {
    /// Every room document of the type.
    case all

    /// No parameters.
    typealias Bindings = NoBindings
    /// One document.
    typealias Row = MarkedUnreadRow

    /// The SQL: scope 2 is a room's account data.
    var sql: StaticString { "SELECT room_nid, content FROM account_data WHERE scope = 2 AND type = 'm.marked_unread'" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}
