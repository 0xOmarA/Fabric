internal import FabricCore
package import FabricStore
internal import Synchronization

/// The account store's side of the search file (search engine options 4.4): `search_outbox` holds one row per message,
/// and one per removed conversation, whose search-file change a store transaction committed, until the search file's
/// database file is known to hold it.
///
/// The search file commits separately from the store (its own connection now, its own WAL once attached), so a crash
/// can land between the store's commit and the search file's. The order is fixed: the store's transaction writes the
/// outbox rows (`SearchFileStage`), then the drain (`SearchOutboxDrain`) reads them from a snapshot, writes the search
/// file and records in the same search-file transaction the highest store commit it applied (`appliedCommit`). A row is
/// deleted only once a checkpoint pass has made its commit durable in the search file's database file
/// (`checkpointedCommit`), so the file may commit with `synchronous = NORMAL`: at the next open the drain redoes exactly
/// the rows above the file's `appliedCommit`.
struct OutboxRow: SQLRowDecodable, Sendable, Equatable {
    /// The order of writing.
    let seq: Int64
    /// Write, remove, or remove a conversation.
    let change: SearchOutboxChange
    /// The message (nil for a conversation's removal).
    let event: EventId?
    /// The message's conversation, or the conversation removed.
    let room: RoomId
    /// The content version written (empty for a removal).
    let contentVersion: [UInt8]
    /// The store commit that wrote the row.
    let writtenCommit: Int64

    /// Decodes `seq, change, event_id, room_id, content_version, written_commit`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        seq = try row.int64(0)
        change = try row.code(SearchOutboxChange.self, 1)
        do {
            event = try row.optionalText(2).map { value throws(IdentifierError) in try EventId(value) }
        } catch {
            throw row.failure(2, .outOfRange)
        }
        do {
            room = try RoomId(try row.text(3))
        } catch {
            throw row.failure(3, .outOfRange)
        }
        contentVersion = try row.blob(4)
        writtenCommit = try row.int64(5)
    }
}

extension SearchOutboxChange: PersistedCode {}

/// The outbox's writes.
/// Every transaction that changes messages.
enum OutboxWrite: SearchStatement, HotStatement {
    /// A message's change, replacing any earlier one of the same message.
    case message
    /// A conversation's removal, replacing an earlier one of the same conversation.
    case conversation
    /// Every row the search file's database file is known to hold.
    case deleteDurable

    typealias Bindings = OutboxBindings

    var sql: StaticString {
        switch self {
        case .message:
            """
            INSERT INTO search_outbox (change, event_id, room_id, content_version, written_commit) VALUES (?, ?, ?, ?, ?)
            ON CONFLICT (event_id) WHERE event_id IS NOT NULL DO UPDATE SET change = excluded.change,
              room_id = excluded.room_id, content_version = excluded.content_version, written_commit = excluded.written_commit
            """
        case .conversation:
            """
            INSERT INTO search_outbox (change, event_id, room_id, content_version, written_commit) VALUES (3, NULL, ?, x'', ?)
            ON CONFLICT (room_id) WHERE change = 3 DO UPDATE SET written_commit = excluded.written_commit
            """
        case .deleteDurable:
            "DELETE FROM search_outbox WHERE written_commit <= ?"
        }
    }
}

enum OutboxBindings: SQLBindable {
    /// One message's row.
    case message(SearchOutboxChange, EventId, RoomId, [UInt8], commit: Int64)
    /// One conversation's removal.
    case conversation(RoomId, commit: Int64)
    /// The durable commit.
    case through(Int64)

    /// Binds the case's values in statement order.
    func bind(to cursor: inout BindingCursor) throws(StoreFailure) {
        switch self {
        case .message(let change, let event, let room, let version, let commit):
            try change.bind(to: &cursor)
            try event.bind(to: &cursor)
            try room.bind(to: &cursor)
            try cursor.bind(version)
            try cursor.bind(commit)
        case .conversation(let room, let commit):
            try room.bind(to: &cursor)
            try cursor.bind(commit)
        case .through(let commit):
            try cursor.bind(commit)
        }
    }
}

/// The outbox's reads, through `search_outbox_commit`.
enum OutboxQuery: StoreQuery, SearchStatement {
    /// The first rows written after a commit, in commit order.
    case after
    /// The rows of one commit after a row, completing a chunk to its last commit's end.
    case restOfCommit
    /// Every row of one commit.
    case ofCommit

    /// The bounds.
    typealias Bindings = OutboxQueryBindings
    typealias Row = OutboxRow

    var sql: StaticString {
        switch self {
        case .after:
            """
            SELECT seq, change, event_id, room_id, content_version, written_commit FROM search_outbox WHERE written_commit > ?
            ORDER BY written_commit, seq LIMIT ?
            """
        case .restOfCommit:
            """
            SELECT seq, change, event_id, room_id, content_version, written_commit FROM search_outbox
            WHERE written_commit = ? AND seq > ? ORDER BY seq
            """
        case .ofCommit:
            """
            SELECT seq, change, event_id, room_id, content_version, written_commit FROM search_outbox
            WHERE written_commit = ? ORDER BY seq
            """
        }
    }
}

enum OutboxQueryBindings: SQLBindable {
    /// After a commit, at most `limit` rows.
    case after(Int64, limit: Int64)
    /// The rest of a commit after a row.
    case rest(of: Int64, after: Int64)
    /// One commit.
    case commit(Int64)

    func bind(to cursor: inout BindingCursor) throws(StoreFailure) {
        switch self {
        case .after(let commit, let limit):
            try cursor.bind(commit)
            try cursor.bind(limit)
        case .rest(let commit, let seq):
            try cursor.bind(commit)
            try cursor.bind(seq)
        case .commit(let commit):
            try cursor.bind(commit)
        }
    }
}

/// The newest commit in the outbox and how many rows it wrote.
struct NewestOutboxCommit: SQLRowDecodable, Sendable {
    let commit: Int64
    let rows: Int

    /// Decodes `commit, rows`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        commit = try row.int64(0)
        rows = Int(try row.int64(1))
    }
}

/// Search outbox progress relative to the store commit.
enum SearchOutboxSQL {
    /// Reads the newest commit of the outbox.
    /// The newest.
    static let newest: some StoreQuery<NoBindings, NewestOutboxCommit> = SearchModule.query(
        "SELECT written_commit, count(*) FROM search_outbox WHERE written_commit = (SELECT max(written_commit) FROM search_outbox) GROUP BY written_commit"
    )

    /// Counts the rows after a commit.
    /// After a commit.
    /// Binds the commit.
    static let countAfter: some StoreQuery<Int64, Int64> = SearchModule.query("SELECT count(*) FROM search_outbox WHERE written_commit > ?")

    /// The store's last commit (`store_meta.commit_seq`).
    /// The counter.
    static let currentCommit: some StoreQuery<NoBindings, Int64> = CoreModule.query("SELECT commit_seq FROM store_meta WHERE id = 1")

    /// Reads the store's copy of the applied commit.
    /// Binds the key.
    static let seenApplied: some StoreQuery<String, Int64> = SearchModule.query("SELECT value FROM search_state WHERE key = ?")
}

/// What the search file holds, shared by the stage that deletes applied outbox rows and the drain that applies them.
///
/// `applied` is the highest store commit the file's last transaction recorded; `durable` the highest one a checkpoint
/// pass has since copied into the file's synced database file (`CheckpointObserver`). The file commits with
/// `synchronous = NORMAL`, so a power cut can take its last commits with it; outbox rows therefore go only up to
/// `durable`. Replay anything newer from the outbox after a power cut.
package final class SearchFileProgress: CheckpointObserver {
    /// The applied and checkpointed commits.
    private let state = Mutex(ProgressState())

    /// Nothing known yet.
    package init() {}

    /// The applied commit, if known.
    package var applied: Int64? {
        state.withLock { $0.applied }
    }

    /// Only a checkpoint can make an outbox row disposable.
    package var deletable: Int64? {
        state.withLock { $0.durable }
    }

    /// Records that the search file's last transaction holds every change up to `commit`.
    func advance(to commit: Int64) {
        state.withLock { state in
            state.applied = max(state.applied ?? commit, commit)
        }
    }

    /// A replacement must establish its own checkpoint.
    func replace(appliedBy commit: Int64) {
        state.withLock { state in
            state.applied = commit
            state.durable = nil
            state.generation += 1
        }
    }

    /// The current file's `checkpointedCommit`: the checkpointer of an attached search file records it after a pass that
    /// copied every frame (`BackgroundCheckpointer`), and the drain reads it before each chunk.
    func learnDurable(_ commit: Int64) {
        state.withLock { state in
            state.durable = max(state.durable ?? commit, commit)
        }
    }

    /// The applied commit now, tagged with the file's generation so a pass of a replaced file teaches nothing.
    package func checkpointStarting() -> Int64? {
        state.withLock { state in
            state.applied.map { ($0 << 8) | (state.generation & 0xFF) }
        }
    }

    /// The search file's database file holds every change up to the mark's commit.
    package func checkpointMadeDurable(_ mark: Int64) {
        state.withLock { state in
            guard mark & 0xFF == state.generation & 0xFF else {
                return
            }
            let commit = mark >> 8
            state.durable = max(state.durable ?? commit, commit)
        }
    }
}

/// `SearchFileProgress`' state.
private struct ProgressState: Sendable {
    /// The applied commit, nil while unknown.
    var applied: Int64?
    /// The highest applied commit a complete checkpoint pass made durable, nil until one has.
    var durable: Int64?
    /// Generation changes so far.
    var generation: Int64 = 0
}

/// The account store's own copy of the search file's applied commit, as the store last saw it durable
/// (`SearchStateKey.appliedCommit`), which every open compares with the file's: a file that holds less than the store
/// saw durable, or more than the store committed, is rebuilt; the outbox alone does not decide (sealed-pages review,
/// finding 6). Since the store records only what a checkpoint made durable, a power cut never makes the file fall
/// behind it.
enum StoreSeenApplied: SearchStatement {
    /// Raises the stored value to the given commit.
    case raise

    /// The key and the commit.
    typealias Bindings = Parameters<String, Int64>

    var sql: StaticString {
        """
        INSERT INTO search_state (key, value) VALUES (?1, ?2)
        ON CONFLICT (key) DO UPDATE SET value = max(value, excluded.value)
        """
    }

    /// `SearchStateKey.appliedCommit`.
    static let key = SearchStateKey.appliedCommit.rawValue
}

/// The live path's first half, run inside the store's transaction (search engine options 4.4): for every message the
/// transaction changed, an outbox row saying whether the search file must write or remove it, one row for every
/// conversation forgotten in it, and the deletion of the rows the search file's database file holds.
///
/// It reads the event's row only (no decryption, no text): the drain classifies and analyses from a snapshot after the
/// commit. A message that became readable (in clear, decrypted on arrival or later, from the backup), was edited or
/// had its edit removed gets an upsert at its new content version. Redaction removes
/// the message. Forgetting removes the whole conversation. Leaving keeps history.
package struct SearchFileStage: Projection {
    /// `SearchFile`.
    package static let name = ProjectionName("SearchFile")
    /// After the per-event and per-room projections, with the blind index.
    package static let stage = ProjectionStage.deferredMarks
    /// What changes a message's text, its readability or its existence, and a conversation's membership.
    package static let inputs: Set<InputKind> = [.timeline, .decryption, .relations, .redactions, .membership]
    /// Search coverage, as the blind index; nothing reads it as an input.
    package static let output = InputKind.searchCoverage

    /// The input kinds whose `.event` scopes name messages to look at again.
    static let eventKinds: [InputKind] = [.timeline, .decryption, .relations, .redactions]
    /// The input kinds whose room scopes may name a forgotten conversation.
    static let roomKinds: [InputKind] = [.membership, .timeline]

    let progress: SearchFileProgress

    /// A stage sharing `progress` with the drain.
    package init(progress: SearchFileProgress) {
        self.progress = progress
    }

    /// Deletes the durable rows and writes one row per changed message and forgotten conversation (O(changed rows)).
    package func apply(_ dirty: DirtySet, in txn: inout WriteTransaction) throws(StoreFailure) {
        if let deletable = progress.deletable {
            try txn.execute(OutboxWrite.deleteDurable, .through(deletable), effect: .bookkeeping)
            try txn.execute(StoreSeenApplied.raise, Parameters(StoreSeenApplied.key, deletable), effect: .bookkeeping)
        }
        var seen = Set<EventId>()
        var rows: [(EventId, RoomId, OutboxDecision)] = []
        for kind in Self.eventKinds {
            for case .event(let room, let event) in dirty.scopes(of: kind) where seen.insert(event).inserted {
                guard case .interned(let reference) = try txn.lookup(event) else { continue }
                let decision = try Self.decision(for: reference.nid, in: txn)
                if decision != .none { rows.append((event, room, decision)) }
            }
        }
        var forgotten: [RoomId] = []
        var checked = Set<RoomId>()
        for kind in Self.roomKinds {
            for scope in dirty.scopes(of: kind) {
                guard case .inside(let room) = scope.room, checked.insert(room).inserted,
                    try !txn.query(forgottenConversationQuery, Parameters("compaction", Array(room.rawValue.utf8))).isEmpty
                else {
                    continue
                }
                forgotten.append(room)
            }
        }
        guard !rows.isEmpty || !forgotten.isEmpty else {
            return
        }
        let commit = try txn.query(PendingCommitQuery.next, NoBindings()).first ?? 0
        for (event, room, decision) in rows {
            switch decision {
            case .upsert(let version):
                try txn.execute(OutboxWrite.message, .message(.upsert, event, room, version, commit: commit), effect: .bookkeeping)
            case .removal:
                try txn.execute(OutboxWrite.message, .message(.removal, event, room, [], commit: commit), effect: .bookkeeping)
            case .none:
                continue
            }
        }
        for room in forgotten {
            try txn.execute(OutboxWrite.conversation, .conversation(room, commit: commit), effect: .bookkeeping)
        }
    }

    /// Writes an upsert row for every message of the scope's room this store holds, so the drain compares each with
    /// the search file (repair; O(room), as every rebuild).
    package func rebuild(_ scope: DirtyScope, in txn: inout WriteTransaction) throws(StoreFailure) {
        guard case .inside(let roomId) = scope.room, case .interned(let room) = try txn.lookup(roomId) else {
            return
        }
        let commit = try txn.query(PendingCommitQuery.next, NoBindings()).first ?? 0
        for raw in try txn.query(roomMessageEventsQuery, room) {
            guard let nid = try? EventNid(raw), case .interned(let event) = try txn.identifier(of: nid),
                case .upsert(let version) = try Self.decision(for: nid, in: txn)
            else {
                continue
            }
            try txn.execute(OutboxWrite.message, .message(.upsert, event, roomId, version, commit: commit), effect: .bookkeeping)
        }
    }

    /// No digest: the search file is compared with the store by the drain and the search file's own checks, not by the
    /// store's projection audit, which cannot read the other file.
    package func digest(_ scope: DirtyScope, from snapshot: borrowing ReadTransaction) throws(StoreFailure) -> ProjectionDigest {
        SearchDigest.empty
    }

    /// No stored digest (see `digest`).
    package func storedDigest(_ scope: DirtyScope, in snapshot: borrowing ReadTransaction) throws(StoreFailure)
        -> ProjectionDigest
    {
        SearchDigest.empty
    }

    /// What the outbox must say about `event` from its row alone.
    static func decision<Store: SearchReading & ~Copyable>(for event: EventNid, in store: borrowing Store) throws(StoreFailure)
        -> OutboxDecision
    {
        guard let stored = try store.query(StoredSearchEventQuery.byNid, event).first else {
            return .none
        }
        guard !stored.isState else {
            return .none
        }
        guard stored.redaction == .none else {
            return .removal
        }
        guard SearchClassifier.indexableTypes.contains(stored.type) || stored.type == SearchClassifier.encryptedType,
            case .present(let version, _) = stored.effective
        else {
            return .none
        }
        return .upsert(version)
    }
}

/// What the stage writes for one event.
enum OutboxDecision: Equatable {
    /// Nothing: not a message, or not placed by the relations index yet.
    case none
    /// Write the message at this content version.
    case upsert([UInt8])
    /// Remove the message.
    case removal
}

/// Whether a conversation waits for the forgotten-room deletion: FabricWork's `job_mark` of the compaction job keyed by
/// the room ID (`ForgottenRooms.schedule`, written in the transaction that records the forget).
/// Reads FabricWork's table.
/// Once per room a transaction's membership or timeline touched.
/// Binds the job's name and the room ID's bytes.
private let forgottenConversationQuery: some HotQuery<Parameters<String, [UInt8]>, Int64> = SearchModule.hotQuery(
    "SELECT 1 FROM job_mark WHERE job = ?1 AND item = ?2"
)

/// The message events of one room, for the stage's rebuild.
/// Binds the room.
/// The types `SearchClassifier` indexes, through `event_room_type`.
private let roomMessageEventsQuery: some StoreQuery<RoomNid, Int64> = SyncModule.query(
    """
    SELECT event_nid FROM event WHERE room_nid = ?1 AND type IN
      ('m.room.message', 'm.sticker', 'm.poll.start', 'org.matrix.msc3381.poll.start', 'm.room.encrypted')
    """
)
