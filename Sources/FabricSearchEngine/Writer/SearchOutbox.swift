internal import FabricCore
internal import FabricJSON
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
/// the rows above the file's `appliedCommit`, and a power cut is repaired, never answered with a rebuild. Rows name the
/// message and the conversation by their identifiers, so a deletion still reaches a message whose interned number
/// eviction dropped.

/// What one outbox row asks the search file to do.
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
enum OutboxWrite: StoreStatement {
    /// A message's change, replacing any earlier one of the same message.
    case message
    /// A conversation's removal, replacing an earlier one of the same conversation.
    case conversation
    /// Every row the search file's database file is known to hold.
    case deleteDurable

    /// The bindings.
    typealias Bindings = OutboxBindings

    /// The SQL.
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
    /// The search module.
    var module: SchemaModuleID { .search }
    /// Every transaction that changes messages.
    var heat: StatementHeat { .hot }
}

/// The bindings of `OutboxWrite`.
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
enum OutboxQuery: StoreQuery {
    /// The first rows written after a commit, in commit order.
    case after
    /// The rows of one commit after a row, completing a chunk to its last commit's end.
    case restOfCommit
    /// Every row of one commit.
    case ofCommit

    /// The bounds.
    typealias Bindings = OutboxQueryBindings
    /// A row.
    typealias Row = OutboxRow

    /// The SQL.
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
    /// The search module.
    var module: SchemaModuleID { .search }
}

/// The bindings of `OutboxQuery`.
enum OutboxQueryBindings: SQLBindable {
    /// After a commit, at most `limit` rows.
    case after(Int64, limit: Int64)
    /// The rest of a commit after a row.
    case rest(of: Int64, after: Int64)
    /// One commit.
    case commit(Int64)

    /// Binds the case's values.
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
    /// The commit.
    let commit: Int64
    /// Its rows.
    let rows: Int

    /// Decodes `commit, rows`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        commit = try row.int64(0)
        rows = Int(try row.int64(1))
    }
}

/// Reads the newest commit of the outbox.
enum OutboxNewestQuery: StoreQuery {
    /// The newest.
    case newest

    /// No parameters.
    typealias Bindings = NoBindings
    /// The commit and its rows.
    typealias Row = NewestOutboxCommit

    /// The SQL.
    var sql: StaticString {
        "SELECT written_commit, count(*) FROM search_outbox WHERE written_commit = (SELECT max(written_commit) FROM search_outbox) GROUP BY written_commit"
    }
    /// The search module.
    var module: SchemaModuleID { .search }
}

/// Counts the rows after a commit.
enum OutboxCountQuery: StoreQuery {
    /// After a commit.
    case after

    /// The commit.
    typealias Bindings = Int64
    /// The count.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString { "SELECT count(*) FROM search_outbox WHERE written_commit > ?" }
    /// The search module.
    var module: SchemaModuleID { .search }
}

/// The store's last commit (`store_meta.commit_seq`).
enum StoreCommitQuery: StoreQuery {
    /// The counter.
    case current

    /// No parameters.
    typealias Bindings = NoBindings
    /// The commit.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString { "SELECT commit_seq FROM store_meta WHERE id = 1" }
    /// The core module's table.
    var module: SchemaModuleID { .core }
}

/// What the search file holds, shared by the stage that deletes applied outbox rows and the drain that applies them.
///
/// `applied` is the highest store commit the file's last transaction recorded; `durable` the highest one a checkpoint
/// pass has since copied into the file's synced database file (`CheckpointObserver`). The file commits with
/// `synchronous = NORMAL`, so a power cut can take its last commits with it; outbox rows therefore go only up to
/// `durable`, and an ordinary power cut is always repaired from the outbox, never answered with a rebuild: for an
/// evicted message the search record is the only copy of its text, which a rebuild from the store cannot bring back
/// (the lead's rule of 2026-11-17).
///
/// While the file's generation changes (a new key, or a rebuild of the whole file built beside the old one from a
/// snapshot at commit P), `retain(through:)` keeps every outbox row written after P as well, until
/// `replace(appliedBy:)` makes the new file the one the drain writes, which redoes them (sealed-pages review,
/// finding 5).
package final class SearchFileProgress: CheckpointObserver {
    /// The commits and the retention.
    private let state = Mutex(ProgressState())

    /// Nothing known yet.
    package init() {}

    /// The applied commit, if known.
    package var applied: Int64? {
        state.withLock { $0.applied }
    }

    /// The highest commit whose outbox rows may be deleted: the durable commit, capped by a retained snapshot.
    package var deletable: Int64? {
        state.withLock { state in
            guard let durable = state.durable else {
                return nil
            }
            return state.retained.map { min($0, durable) } ?? durable
        }
    }

    /// The current file's salt once its move finished and a checkpoint made that durable
    /// (`SearchFileLiveIndex.mirrorMoved(salt:)`): the stage records it as `SearchStateKey.moved`. Nil before, and again
    /// after a generation change, whose new file proves its own.
    package var movedSalt: [UInt8]? {
        state.withLock { $0.movedSalt }
    }

    /// The current file's move finished durably.
    func finishMove(salt: [UInt8]) {
        state.withLock { $0.movedSalt = salt }
    }

    /// Records that the search file's last transaction holds every change up to `commit`.
    func advance(to commit: Int64) {
        state.withLock { state in
            state.applied = max(state.applied ?? commit, commit)
        }
    }

    /// Keeps every outbox row written after `snapshot` until `replace(appliedBy:)`.
    package func retain(through snapshot: Int64) {
        state.withLock { $0.retained = snapshot }
    }

    /// The new generation's file holds every change up to `commit` and nothing after: the drain continues from there
    /// and the retention ends; what is durable in it is learnt from its own checkpoints.
    func replace(appliedBy commit: Int64) {
        state.withLock { state in
            state.applied = commit
            state.durable = nil
            state.retained = nil
            state.movedSalt = nil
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
    /// The snapshot commit of a generation change in progress.
    var retained: Int64?
    /// Generation changes so far.
    var generation: Int64 = 0
    /// The current file's salt once its move finished durably.
    var movedSalt: [UInt8]?
}

/// The store's mirror of a finished move (`SearchStateKey.moved`): the salt of the file whose move a checkpoint made
/// durable, written by the stage, unchanged when it already holds it.
enum StoreMovedMirror: StoreStatement {
    /// Sets the salt.
    case set

    /// The key and the salt.
    typealias Bindings = Parameters<String, [UInt8]>

    /// The SQL.
    var sql: StaticString {
        """
        INSERT INTO search_state (key, value) VALUES (?1, ?2)
        ON CONFLICT (key) DO UPDATE SET value = excluded.value WHERE value IS NOT excluded.value
        """
    }
    /// The search module.
    var module: SchemaModuleID { .search }
}

/// The account store's own copy of the search file's applied commit, as the store last saw it durable
/// (`SearchStateKey.appliedCommit`), which every open compares with the file's: a file that holds less than the store
/// saw durable, or more than the store committed, is rebuilt; the outbox alone does not decide (sealed-pages review,
/// finding 6). Since the store records only what a checkpoint made durable, a power cut never makes the file fall
/// behind it.
enum StoreSeenApplied: StoreStatement {
    /// Raises the stored value to the given commit.
    case raise

    /// The key and the commit.
    typealias Bindings = Parameters<String, Int64>

    /// The SQL.
    var sql: StaticString {
        """
        INSERT INTO search_state (key, value) VALUES (?1, ?2)
        ON CONFLICT (key) DO UPDATE SET value = max(value, excluded.value)
        """
    }
    /// The search module.
    var module: SchemaModuleID { .search }

    /// `SearchStateKey.appliedCommit`.
    static let key = SearchStateKey.appliedCommit.rawValue
}

/// Reads the store's copy of the applied commit.
enum StoreSeenAppliedQuery: StoreQuery {
    /// The value.
    case value

    /// The key.
    typealias Bindings = String
    /// The commit.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString { "SELECT value FROM search_state WHERE key = ?" }
    /// The search module.
    var module: SchemaModuleID { .search }
}

/// The live path's first half, run inside the store's transaction (search engine options 4.4): for every message the
/// transaction changed, an outbox row saying whether the search file must write or remove it, one row for every
/// conversation forgotten in it, and the deletion of the rows the search file's database file holds.
///
/// It reads the event's row only (no decryption, no text): the drain classifies and analyses from a snapshot after the
/// commit. A message that became readable (in clear, decrypted on arrival or later, from the backup), was edited or
/// had its edit removed gets `upsert` at its new content version; a redacted one `removal`, also when eviction already
/// took its row or its interned number: the stored redaction event itself asks for the removal of a target the store
/// no longer holds, because the sync's cascade marks nothing for such a target, so a message deleted by its sender is
/// never found again. An evicted message
/// gets nothing: eviction never removes a search record (part D's decision of 2026-11-16). A conversation whose history
/// waits for the forgotten-room deletion (`compaction`'s mark, DC 16) gets `conversationRemoval`: forgetting removes
/// every record of it at once and for good; leaving keeps them (the lead's decision of 2026-11-17).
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

    /// What the search file holds.
    let progress: SearchFileProgress

    /// A stage sharing `progress` with the drain.
    package init(progress: SearchFileProgress) {
        self.progress = progress
    }

    /// Deletes the durable rows and writes one row per changed message and forgotten conversation (O(changed rows)).
    package func apply(_ dirty: DirtySet, in txn: inout WriteTransaction) throws(StoreFailure) {
        if let deletable = progress.deletable {
            try Self.confirmEdits(through: deletable, in: &txn)
            try txn.execute(OutboxWrite.deleteDurable, .through(deletable), effect: .bookkeeping)
            try txn.execute(StoreSeenApplied.raise, Parameters(StoreSeenApplied.key, deletable), effect: .bookkeeping)
        }
        if let salt = progress.movedSalt {
            try txn.execute(StoreMovedMirror.set, Parameters(SearchStateKey.moved.rawValue, salt), effect: .bookkeeping)
        }
        var touched: [EventId: TouchedEvent] = [:]
        var order: [EventId] = []
        for kind in Self.eventKinds {
            for case .event(let room, let event) in dirty.scopes(of: kind) {
                if touched[event] == nil {
                    order.append(event)
                    touched[event] = TouchedEvent(room: room, redacted: false)
                }
                if kind == .redactions {
                    touched[event]?.redacted = true
                }
            }
        }
        var rows: [(EventId, RoomId, OutboxDecision)] = []
        for event in order {
            guard let touch = touched[event] else {
                continue
            }
            let decision: OutboxDecision
            if case .interned(let reference) = try txn.lookup(event) {
                decision = try Self.decision(for: reference.nid, in: txn)
            } else {
                decision = .absent
            }
            switch decision {
            case .absent where touch.redacted:
                rows.append((event, touch.room, .removal))
            case .absent, .none:
                continue
            case .upsert, .removal:
                rows.append((event, touch.room, decision))
            case .redaction(let target):
                if try Self.holdsNoRow(of: target, in: txn) {
                    rows.append((target, touch.room, .removal))
                }
            }
        }
        var forgotten: [RoomId] = []
        var checked = Set<RoomId>()
        for kind in Self.roomKinds {
            for scope in dirty.scopes(of: kind) {
                guard case .inside(let room) = scope.room, checked.insert(room).inserted,
                    try !txn.query(ForgottenConversationQuery.mark, Parameters("compaction", Array(room.rawValue.utf8))).isEmpty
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
            case .absent, .none, .redaction:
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
        for raw in try txn.query(RoomMessageEventsQuery.ofRoom, room) {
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
            return .absent
        }
        guard !stored.isState else {
            return .none
        }
        if stored.type == Self.redactionType {
            return Self.redactedTarget(stored.raw).map(OutboxDecision.redaction) ?? .none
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

extension SearchFileStage {
    /// The redaction event type.
    static let redactionType = "m.room.redaction"

    /// Before the durable rows go: for each durable write of an edit whose original the store no longer holds, the
    /// search file holds the edit's text under `SearchKeptRows.editVersion(of:)`, so the original's kept row becomes
    /// `current` (`SearchKeptRows.confirm`, which leaves a row at another version, a newer edit's, as it is).
    static func confirmEdits(through commit: Int64, in txn: inout WriteTransaction) throws(StoreFailure) {
        for text in try txn.query(DurableWritesQuery.events, commit) {
            guard let event = try? EventId(text), case .interned(let reference) = try txn.lookup(event),
                let raw = try txn.query(EventFactsQuery.byNid, reference.nid).first?.raw,
                let target = SearchOutboxDrain.replacedTarget(raw), try holdsNoRow(of: target, in: txn)
            else {
                continue
            }
            try SearchKeptRows.confirm(target, version: SearchKeptRows.editVersion(of: event), in: &txn)
        }
    }

    /// The event a redaction names: `redacts` at the top level (room versions up to 10) or in `content` (11 and later).
    static func redactedTarget(_ raw: [UInt8]) -> EventId? {
        guard let root = try? JSONDocument.parse(raw).root else {
            return nil
        }
        let named = (try? root["redacts"]?.string()) ?? (try? root["content"]?["redacts"]?.string())
        return named.flatMap { try? EventId($0) }
    }

    /// Whether the store holds no row of `event`: the redaction's cascade then marks nothing (`RedactionCascade.apply`
    /// answers `awaitingTarget` and only records the redaction as waiting), so the stage itself asks for the removal.
    static func holdsNoRow(of event: EventId, in txn: borrowing WriteTransaction) throws(StoreFailure) -> Bool {
        guard case .interned(let reference) = try txn.lookup(event) else {
            return true
        }
        return try txn.query(StoredSearchEventQuery.byNid, reference.nid).isEmpty
    }
}

/// The messages of the durable write rows, for the edits' confirmation.
enum DurableWritesQuery: StoreQuery {
    /// Up to a commit.
    case events

    /// The commit.
    typealias Bindings = Int64
    /// The event ID's text.
    typealias Row = String

    /// The SQL, through `search_outbox_commit`.
    var sql: StaticString { "SELECT event_id FROM search_outbox WHERE written_commit <= ? AND change = 1" }
    /// The search module.
    var module: SchemaModuleID { .search }
    /// Every transaction that deletes durable rows.
    var heat: StatementHeat { .hot }
}

/// One event the transaction touched.
private struct TouchedEvent {
    /// Its conversation, as the mark names it.
    let room: RoomId
    /// Whether a redaction marked it.
    var redacted: Bool
}

/// What the stage writes for one event.
enum OutboxDecision: Equatable {
    /// The store holds no row of it (evicted, or never stored): nothing, unless a redaction names it.
    case absent
    /// Nothing: not a message, or not placed by the relations index yet.
    case none
    /// Write the message at this content version.
    case upsert([UInt8])
    /// Remove the message.
    case removal
    /// A redaction of this event: its removal, when the store no longer holds the event (evicted).
    case redaction(EventId)
}

/// Whether a conversation waits for the forgotten-room deletion: FabricWork's `job_mark` of the compaction job keyed by
/// the room ID (`ForgottenRooms.schedule`, written in the transaction that records the forget).
enum ForgottenConversationQuery: StoreQuery {
    /// The mark.
    case mark

    /// The job's name and the room ID's bytes.
    typealias Bindings = Parameters<String, [UInt8]>
    /// 1 when marked.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString { "SELECT 1 FROM job_mark WHERE job = ?1 AND item = ?2" }
    /// The search module, reading FabricWork's table.
    var module: SchemaModuleID { .search }
    /// Once per room a transaction's membership or timeline touched.
    var heat: StatementHeat { .hot }
}

/// The message events of one room, for the stage's rebuild.
enum RoomMessageEventsQuery: StoreQuery {
    /// By room.
    case ofRoom

    /// The room.
    typealias Bindings = RoomNid
    /// An event's integer.
    typealias Row = Int64

    /// The SQL: the types `SearchClassifier` indexes, through `event_room_type`.
    var sql: StaticString {
        """
        SELECT event_nid FROM event WHERE room_nid = ?1 AND type IN
          ('m.room.message', 'm.sticker', 'm.poll.start', 'org.matrix.msc3381.poll.start', 'm.room.encrypted')
        """
    }
    /// The sync module's tables.
    var module: SchemaModuleID { .sync }
}
