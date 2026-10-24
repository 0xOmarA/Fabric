package import FabricCore
internal import FabricJSON
internal import FabricProtocol
package import FabricStore
package import FabricWork
internal import os

/// `sync.carryHeld` (DC 9.10): publishes, from a new store of the user, what a retired guest store held on the Mac (its
/// read positions, fully-read markers, marked-unread flags and direct chats), after an upgrade onto another device or a
/// member sign-in of the guest's user, where the publication of DC 9.10 "Upgrade" cannot run in the store that holds them.
///
/// It runs once the new store's first skeleton has committed. Each source (a retired store of the user whose registry
/// access is `guest`, whatever its retirement reason) is read with its own key (`HeldValueSources.open`, as
/// `e2ee.salvageRetired` reads), and in one fenced transaction its values are applied to the rooms the new store holds as
/// joined, exactly as the member's own commands would (`MarkerImport`, never backwards; the marked-unread flag; the
/// `m.direct` edit), and the source's key is recorded in `carried_from`, so a kill repeats the job and a finished source
/// never runs again. A room the new store does not hold as joined is skipped. A source is read and recorded only once its
/// previous owner can no longer commit to it (PLAN W12.4 build note d): a yielding guest owner may still commit a held
/// value, so until its `owner.lock` is free the chunk fails as transient and waits out the backoff. A source that can
/// never be read is recorded like a finished one. App only, member owners only, priority 3. The debug crash point
/// `carryHeld.afterRead` sits between a source's read and the transaction that applies it (a kill during the carry).
///
/// ```swift
/// try jobs.register(CarryHeldJob(account: me, kinds: kinds, sources: heldSources))
/// ```
package struct CarryHeldJob: DeferredJob {
    /// `sync.carryHeld`.
    package static let name = JobName("sync.carryHeld")
    /// The app only.
    package static let drainPolicy = DrainPolicy.appOnly
    /// Level 3.
    package static let priority = JobPriority.elevated

    /// The account whose markers these become.
    private let account: UserId
    /// The marker import the values go through.
    private let markers: MarkerImport
    /// Queues the `m.direct` edits.
    private let documents: SharedDocumentImport
    /// The retired guest stores of the user.
    private let sources: any HeldValueSources

    /// A job carrying `sources`' held values into `account`'s store, creating intents of `kinds`.
    package init(account: UserId, kinds: IntentKindRegistry, sources: any HeldValueSources) {
        self.account = account
        markers = MarkerImport(account: account, kinds: kinds, publication: .published)
        documents = SharedDocumentImport(kinds: kinds)
        self.sources = sources
    }

    /// The first source not yet carried, once the store's first sync committed.
    package func prepareChunk(_ snapshot: borrowing ReadTransaction) throws(StoreFailure) -> JobChunkPlanning<AccountKey> {
        guard try snapshot.query(StoreLifecycleQuery.current, NoBindings()).first == StoreLifecycle.initialized.rawValue else {
            return .drained
        }
        for source in sources.sources where try snapshot.query(CarriedFromQuery.ofKey, source.rawValue).isEmpty {
            return .chunk(source)
        }
        return .drained
    }

    /// Reads the source's held values once its previous owner can no longer commit to it.
    package func compute(_ source: AccountKey) async throws(JobFailure) -> CarriedValues {
        guard !(await sources.previousOwnerMayCommit(source)) else {
            Log.sync.notice("a retired guest store's previous owner may still commit; carrying its held values waits")
            throw .classified(.storageTransient)
        }
        let readers: ReaderPool
        switch await sources.open(source) {
        case .readers(let pool): readers = pool
        case .notNow: throw .classified(.storageTransient)
        case .unreadable: return CarriedValues(source: source, receipts: [], markedUnread: [], direct: [])
        }
        let values: CarriedValues
        do {
            values = try await readers.read { snapshot throws(StoreFailure) in try HeldValueReader.read(source, in: snapshot) }.value
        } catch {
            Log.sync.notice("a retired guest store's held values could not be read now: \(String(describing: error), privacy: .public)")
            throw .classified(.storageTransient)
        }
        if case .fail = CrashPoint("carryHeld.afterRead").reach() {
            throw .classified(.storageTransient)
        }
        return values
    }

    /// Applies the values to the rooms the store holds as joined and records the source.
    package func commit(_ values: CarriedValues, in txn: inout WriteTransaction) throws(StoreFailure) -> JobOutcome {
        guard try txn.query(CarriedFromQuery.ofKey, values.source.rawValue).isEmpty else {
            return .discardedStale
        }
        var applied = 0
        for receipt in values.receipts where try Self.isJoined(receipt.room, in: txn) {
            switch receipt.kind {
            case .read(let kind, let thread):
                try markers.receipt(kind, room: receipt.room, event: receipt.event, thread: thread, source: .carriedOver, in: &txn)
            case .fullyRead:
                try markers.fullyRead(room: receipt.room, event: receipt.event, source: .carriedOver, in: &txn)
            }
            applied += 1
        }
        for room in values.markedUnread where try Self.isJoined(room, in: txn) {
            try markers.markedUnread(room: room, flag: .yes, source: .carriedOver, in: &txn)
            applied += 1
        }
        for chat in values.direct where try Self.isJoined(chat.room, in: txn) {
            guard let edit = try? KeyedDocumentEdit(.direct(.add(chat.inviter, chat.room))) else {
                continue
            }
            _ = try documents.enqueue(edit, intent: NewEditIntent(id: IntentID.random(), source: .internalWork, trace: TraceID.random()), in: &txn)
            applied += 1
        }
        try txn.execute(CarriedFromInsert.record, values.source.rawValue, effect: .bookkeeping)
        Log.sync.notice("a retired guest store's held values are carried over: \(applied, privacy: .public)")
        return .progressed(processed: applied)
    }

    /// Whether the store holds `room` as joined.
    private static func isJoined(_ room: RoomId, in txn: borrowing WriteTransaction) throws(StoreFailure) -> Bool {
        guard case .interned(let nid) = try txn.lookup(room), case .known(let meta) = try RoomMetaStore.presence(of: nid, in: txn) else {
            return false
        }
        return meta.ownMembership == .joined
    }
}

/// Where `sync.carryHeld` reads the user's retired guest stores (DC 9.10): FabricRuntime implements it over
/// FabricAccount's `RetiredStores` and the stores' own custody, as for `e2ee.salvageRetired`.
package protocol HeldValueSources: Sendable {
    /// The retired guest stores of the user, in registry order.
    var sources: [AccountKey] { get }
    /// The readers of `source`, opened with its own key, or why not.
    func open(_ source: AccountKey) async -> HeldSourceOpening
    /// Whether a process may still commit to `source` (its `owner.lock` cannot be taken now).
    func previousOwnerMayCommit(_ source: AccountKey) async -> Bool
}

/// What opening a held-value source found.
package enum HeldSourceOpening: Sendable {
    /// Its readers.
    case readers(ReaderPool)
    /// Not now; the chunk fails as transient.
    case notNow
    /// It can never be read; it is recorded as carried with nothing.
    case unreadable
}

/// What a retired guest store held.
package struct CarriedValues: Sendable {
    /// The source.
    let source: AccountKey
    /// Its held markers.
    let receipts: [CarriedMarker]
    /// Its rooms marked unread.
    let markedUnread: [RoomId]
    /// Its held direct chats.
    let direct: [CarriedDirectChat]
}

/// One held marker.
struct CarriedMarker: Sendable {
    /// The room.
    let room: RoomId
    /// The event the marker stands at.
    let event: EventId
    /// Which marker.
    let kind: CarriedMarkerKind
}

/// Which marker a held outbox row is.
enum CarriedMarkerKind: Sendable {
    /// A read receipt of a kind in a thread.
    case read(OwnReceiptKind, MarkerThread)
    /// The fully-read marker.
    case fullyRead
}

/// One held direct chat.
struct CarriedDirectChat: Sendable {
    /// The room.
    let room: RoomId
    /// The inviter it is listed under.
    let inviter: UserId
}

/// Reads a retired guest store's held values by IDs, through its own interning.
enum HeldValueReader {
    /// Every held value of `source`.
    static func read(_ source: AccountKey, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> CarriedValues {
        var receipts: [CarriedMarker] = []
        for row in try snapshot.query(CarriedOutboxQuery.ahead, NoBindings()) {
            guard let room = try? RoomId(row.room), let event = try? EventId(row.event) else {
                continue
            }
            let kind: CarriedMarkerKind
            switch (row.kind, row.thread) {
            case (OwnMarkerKind.fullyRead.rawValue, _):
                kind = .fullyRead
            case (let code, let thread):
                let receipt: OwnReceiptKind = code == OwnMarkerKind.readPrivate.rawValue ? .readPrivate : .read
                switch thread {
                case FabricStore.ReceiptThread.main.rawValue: kind = .read(receipt, .main)
                case FabricStore.ReceiptThread.thread.rawValue:
                    guard let root = row.threadRoot.flatMap({ try? EventId($0) }) else {
                        continue
                    }
                    kind = .read(receipt, .thread(root: root))
                default: kind = .read(receipt, .unthreaded)
                }
            }
            receipts.append(CarriedMarker(room: room, event: event, kind: kind))
        }
        let marked = try snapshot.query(CarriedMarkedUnreadQuery.all, NoBindings()).compactMap { row -> RoomId? in
            guard let root = try? JSONDocument.parse(row.content).root, (try? MarkedUnreadContent(json: root))?.unread == true else {
                return nil
            }
            return try? RoomId(row.room)
        }
        let direct = try snapshot.query(CarriedDirectQuery.all, NoBindings()).compactMap { row -> CarriedDirectChat? in
            guard let room = try? RoomId(row.room), let inviter = try? UserId(row.inviter) else {
                return nil
            }
            return CarriedDirectChat(room: room, inviter: inviter)
        }
        return CarriedValues(source: source, receipts: receipts, markedUnread: marked, direct: direct)
    }
}

/// One held outbox row, by IDs.
private struct CarriedOutboxRow: Sendable, SQLRowDecodable {
    /// The room ID.
    let room: String
    /// The marker kind code.
    let kind: Int64
    /// The thread code.
    let thread: Int64
    /// The thread root's event ID, for a thread receipt.
    let threadRoot: String?
    /// The event ID.
    let event: String

    /// Decodes `room_id, kind, thread, root_event_id, event_id`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        room = try row.text(0)
        kind = try row.int64(1)
        thread = try row.int64(2)
        threadRoot = try row.optionalText(3)
        event = try row.text(4)
    }
}

/// A source's outbox rows ahead of what was sent, with their IDs.
private enum CarriedOutboxQuery: StoreQuery {
    /// Every such row.
    case ahead

    /// No parameters.
    typealias Bindings = NoBindings
    /// One row.
    typealias Row = CarriedOutboxRow

    /// The SQL; a guest's outbox holds a handful of rows.
    var sql: StaticString {
        """
        SELECT r.room_id, o.kind, o.thread, t.event_id, e.event_id FROM receipt_outbox AS o
        JOIN room_ref AS r ON r.room_nid = o.room_nid
        JOIN event_ref AS e ON e.event_nid = o.event_nid
        LEFT JOIN event_ref AS t ON t.event_nid = o.thread_root_nid
        WHERE o.sent_key IS NULL OR o.desired_key > o.sent_key
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// One room's `m.marked_unread` document by room ID.
private struct CarriedMarkedUnreadRow: Sendable, SQLRowDecodable {
    /// The room ID.
    let room: String
    /// The document.
    let content: [UInt8]

    /// Decodes `room_id, content`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        room = try row.text(0)
        content = try row.blob(1)
    }
}

/// A source's `m.marked_unread` documents.
private enum CarriedMarkedUnreadQuery: StoreQuery {
    /// Every room's.
    case all

    /// No parameters.
    typealias Bindings = NoBindings
    /// One document.
    typealias Row = CarriedMarkedUnreadRow

    /// The SQL: scope 2 is a room's account data.
    var sql: StaticString {
        "SELECT r.room_id, a.content FROM account_data AS a JOIN room_ref AS r ON r.room_nid = a.room_nid WHERE a.scope = 2 AND a.type = 'm.marked_unread'"
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// One held direct chat by IDs.
private struct CarriedDirectRow: Sendable, SQLRowDecodable {
    /// The room ID.
    let room: String
    /// The inviter's user ID.
    let inviter: String

    /// Decodes `room_id, user_id`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        room = try row.text(0)
        inviter = try row.text(1)
    }
}

/// A source's held direct chats.
private enum CarriedDirectQuery: StoreQuery {
    /// Every row.
    case all

    /// No parameters.
    typealias Bindings = NoBindings
    /// One row.
    typealias Row = CarriedDirectRow

    /// The SQL.
    var sql: StaticString {
        """
        SELECT r.room_id, u.user_id FROM direct_held AS d JOIN room_ref AS r ON r.room_nid = d.room_nid
        JOIN user_ref AS u ON u.user_nid = d.inviter_nid
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// Whether a source was carried.
private enum CarriedFromQuery: StoreQuery {
    /// By key.
    case ofKey

    /// The account key.
    typealias Bindings = String
    /// The key.
    typealias Row = String

    /// The SQL.
    var sql: StaticString { "SELECT account_key FROM carried_from WHERE account_key = ?" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// Records a carried source.
private enum CarriedFromInsert: StoreStatement {
    /// In the commit that carries it.
    case record

    /// The account key.
    typealias Bindings = String

    /// The SQL.
    var sql: StaticString {
        "INSERT OR IGNORE INTO carried_from (account_key, carried_commit) VALUES (?, (SELECT commit_seq + 1 FROM store_meta WHERE id = 1))"
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// The store's lifecycle.
private enum StoreLifecycleQuery: StoreQuery {
    /// The one row.
    case current

    /// No parameters.
    typealias Bindings = NoBindings
    /// The lifecycle code.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString { "SELECT lifecycle FROM store_meta WHERE id = 1" }
    /// `core`, which owns `store_meta`.
    var module: SchemaModuleID { .core }
}
