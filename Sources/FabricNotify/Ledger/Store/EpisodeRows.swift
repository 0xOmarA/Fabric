internal import FabricCore
internal import FabricStore
internal import FabricSync

/// One `notify_summary` row: a room's summary generation counter and its current generation's tally, never
/// pruned (PN 1.7.1).
struct SummaryRow: Sendable, Equatable, SQLRowDecodable {
    /// The room.
    let room: RoomNid
    /// The current generation (in the identifier `s.<room>.<generation>`).
    let generation: Int64
    /// Summarised candidates of the generation not yet covered.
    let counted: Int64
    /// Of which highlights.
    let highlights: Int64
    /// "More messages".
    let more: MoreMessages
    /// The generation's state.
    let state: SummaryState

    /// Decodes the columns of `SummaryQuery`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        room = try row.roomNid(0)
        generation = try row.int64(1)
        counted = try row.int64(2)
        highlights = try row.int64(3)
        more = try row.code(MoreMessages.self, 4)
        state = try row.code(SummaryState.self, 5)
    }

    /// A row from its parts.
    init(room: RoomNid, generation: Int64, counted: Int64, highlights: Int64, more: MoreMessages, state: SummaryState) {
        self.room = room
        self.generation = generation
        self.counted = counted
        self.highlights = highlights
        self.more = more
        self.state = state
    }
}

/// Reads a room's summary row.
enum SummaryQuery: StoreQuery {
    /// By room.
    case ofRoom

    /// The room.
    typealias Bindings = RoomNid
    /// The row.
    typealias Row = SummaryRow

    /// The SQL.
    var sql: StaticString { "SELECT room_nid, generation, counted, highlights, more, state FROM notify_summary WHERE room_nid = ?1" }
    /// `notify`.
    var module: SchemaModuleID { .notify }
    /// Runs per summarised decision.
    var heat: StatementHeat { .hot }
}

/// Writes a room's summary row.
enum SummaryWrite: StoreStatement {
    /// Inserts or replaces the row.
    case upsert

    /// Every column.
    typealias Bindings = Parameters<RoomNid, Int64, Int64, Int64, MoreMessages, SummaryState>

    /// The SQL.
    var sql: StaticString {
        """
        INSERT INTO notify_summary (room_nid, generation, counted, highlights, more, state) VALUES (?1, ?2, ?3, ?4, ?5, ?6)
        ON CONFLICT (room_nid) DO UPDATE SET generation = excluded.generation, counted = excluded.counted,
          highlights = excluded.highlights, more = excluded.more, state = excluded.state
        """
    }
    /// `notify`.
    var module: SchemaModuleID { .notify }
    /// Runs per summarised decision.
    var heat: StatementHeat { .hot }
}

/// One `notify_episode` row (PN 1.7.5).
struct EpisodeRow: Sendable, Equatable, SQLRowDecodable {
    /// The episode.
    let id: Int64
    /// The request's `SyncPositionDigest` bytes.
    let digest: [UInt8]
    /// Whether the final segment committed.
    let response: EpisodeResponse
    /// Individual grants so far.
    let individualUsed: Int64
    /// Whether the one catch-up sound is spent.
    let sound: EpisodeSound

    /// Decodes the columns of `EpisodeQuery`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        id = try row.int64(0)
        digest = try row.blob(1)
        response = try row.code(EpisodeResponse.self, 2)
        individualUsed = try row.int64(3)
        sound = try row.code(EpisodeSound.self, 4)
    }
}

/// Reads episodes.
enum EpisodeQuery: StoreQuery {
    /// By digest.
    case byDigest

    /// The digest bytes.
    typealias Bindings = [UInt8]
    /// The row.
    typealias Row = EpisodeRow

    /// The SQL.
    var sql: StaticString {
        "SELECT episode_id, since_digest, response, individual_used, sound FROM notify_episode WHERE since_digest = ?1"
    }
    /// `notify`.
    var module: SchemaModuleID { .notify }
    /// Once per sync segment of an episode.
    var heat: StatementHeat { .hot }
}

/// Reads one episode, or the applying ones.
enum EpisodeByIdQuery: StoreQuery {
    /// By ID.
    case byId
    /// Every episode whose response is applying, except the given one (stranded episodes, PN 1.7.5).
    case applyingExcept

    /// The episode ID.
    typealias Bindings = Int64
    /// The row.
    typealias Row = EpisodeRow

    /// The SQL.
    var sql: StaticString {
        switch self {
        case .byId: "SELECT episode_id, since_digest, response, individual_used, sound FROM notify_episode WHERE episode_id = ?1"
        case .applyingExcept:
            "SELECT episode_id, since_digest, response, individual_used, sound FROM notify_episode WHERE response = 1 AND episode_id <> ?1"
        }
    }
    /// `notify`.
    var module: SchemaModuleID { .notify }
    /// Once per final segment.
    var heat: StatementHeat { .hot }
}

/// Writes episodes.
enum EpisodeWrite: StoreStatement {
    /// Opens a new episode.
    case insert

    /// Digest.
    typealias Bindings = [UInt8]

    /// The SQL.
    var sql: StaticString {
        "INSERT INTO notify_episode (since_digest, response, individual_used, sound) VALUES (?1, 1, 0, 1)"
    }
    /// `notify`.
    var module: SchemaModuleID { .notify }
}

/// Updates an episode.
enum EpisodeUpdate: StoreStatement {
    /// Response, individual grants and sound.
    case progress

    /// Response, used, sound, ID.
    typealias Bindings = Parameters<EpisodeResponse, Int64, EpisodeSound, Int64>

    /// The SQL.
    var sql: StaticString { "UPDATE notify_episode SET response = ?1, individual_used = ?2, sound = ?3 WHERE episode_id = ?4" }
    /// `notify`.
    var module: SchemaModuleID { .notify }
    /// Once per decision of an episode.
    var heat: StatementHeat { .hot }
}

/// Deletes an episode that is applied and has no gap work (PN 1.7.5: every episode ends).
enum EpisodeDelete: StoreStatement {
    /// The episode, only when applied and no work row carries it.
    case ifEnded

    /// The episode ID.
    typealias Bindings = Int64

    /// The SQL.
    var sql: StaticString {
        """
        DELETE FROM notify_episode WHERE episode_id = ?1 AND response = 2
          AND NOT EXISTS (SELECT 1 FROM notify_gap_work WHERE episode = ?1)
        """
    }
    /// `notify`.
    var module: SchemaModuleID { .notify }
    /// Runs when an episode may have ended.
    var heat: StatementHeat { .hot }
}

/// One `notify_gap_work` row (PN 1.7.7).
struct GapWorkRow: Sendable, Equatable, SQLRowDecodable {
    /// The intent's ID, the row's key.
    let intent: IntentID
    /// The room.
    let room: RoomNid
    /// The gap as it stands now.
    let gap: GapID
    /// The gap's main-sequence key.
    let gapKey: [UInt8]
    /// Scheduling priority.
    let priority: GapPriority
    /// The commit that placed the gap.
    let originCommit: Int64
    /// Pages placed so far in 100-event units.
    let pagesDone: Int64
    /// The episode whose budget its pages draw on.
    let episode: Int64?

    /// Decodes the columns of `GapWorkQuery`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        intent = try row.intentID(0)
        room = try row.roomNid(1)
        gap = try row.gapID(2)
        gapKey = try row.blob(3)
        priority = try row.code(GapPriority.self, 4)
        originCommit = try row.int64(5)
        pagesDone = try row.int64(6)
        episode = try row.optionalInt64(7)
    }

    /// A row from its parts.
    init(
        intent: IntentID, room: RoomNid, gap: GapID, gapKey: [UInt8], priority: GapPriority, originCommit: Int64, pagesDone: Int64, episode: Int64?
    ) {
        self.intent = intent
        self.room = room
        self.gap = gap
        self.gapKey = gapKey
        self.priority = priority
        self.originCommit = originCommit
        self.pagesDone = pagesDone
        self.episode = episode
    }
}

/// Reads gap work.
enum GapWorkQuery: StoreQuery {
    /// The rows of a room.
    case ofRoom

    /// The room.
    typealias Bindings = RoomNid
    /// The row.
    typealias Row = GapWorkRow

    /// The SQL; served by the `UNIQUE (room_nid, gap_id)` index.
    var sql: StaticString {
        """
        SELECT intent_id, room_nid, gap_id, gap_key, priority, origin_commit, pages_done, episode FROM notify_gap_work WHERE room_nid = ?1
        """
    }
    /// `notify`.
    var module: SchemaModuleID { .notify }
    /// Runs per dirty room with timeline marks.
    var heat: StatementHeat { .hot }
}

/// Reads gap work by its intent.
enum GapWorkByIntentQuery: StoreQuery {
    /// The row whose `intent_id` is the parameter (`GapFillWorkSource.assignment(for:)`).
    case byIntent

    /// The intent bytes.
    typealias Bindings = [UInt8]
    /// The row.
    typealias Row = GapWorkRow

    /// The SQL; served by the primary key.
    var sql: StaticString {
        """
        SELECT intent_id, room_nid, gap_id, gap_key, priority, origin_commit, pages_done, episode FROM notify_gap_work WHERE intent_id = ?1
        """
    }
    /// `notify`.
    var module: SchemaModuleID { .notify }
    /// Runs before every gap-fill page.
    var heat: StatementHeat { .hot }
}

/// The intent of one work row.
struct GapWorkIntent: Sendable, Equatable, SQLRowDecodable {
    /// `intent_id`.
    let intent: IntentID

    /// Decodes `intent_id`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        intent = try row.intentID(0)
    }
}

/// Reads the order in which gap fills start (`GapFillWorkSource.fillOrder(in:)`).
enum GapWorkOrderQuery: StoreQuery {
    /// Every row's intent, most urgent priority first, then the oldest origin commit, then the intent ID.
    case byUrgency

    /// No parameters.
    typealias Bindings = NoBindings
    /// The intent.
    typealias Row = GapWorkIntent

    /// The SQL; reads the whole table, one row per gap that may still hide notifications.
    var sql: StaticString {
        """
        SELECT intent_id FROM notify_gap_work ORDER BY priority, origin_commit, intent_id
        """
    }
    /// `notify`.
    var module: SchemaModuleID { .notify }
    /// Runs in every engine scheduling snapshot while gap fills are live.
    var heat: StatementHeat { .hot }
}

/// Gap IDs only, for the history scheduler's snapshot.
enum ScheduledGaps: StoreQuery {
    case all
    typealias Bindings = NoBindings
    struct Row: Sendable, SQLRowDecodable {
        let gap: GapID
        init(row: borrowing RowCursor) throws(StoreFailure) { gap = try row.gapID(0) }
    }
    var sql: StaticString { "SELECT gap_id FROM notify_gap_work" }
    var module: SchemaModuleID { .notify }
    var heat: StatementHeat { .hot }
}

/// Writes gap work.
enum GapWorkWrite: StoreStatement {
    /// Inserts a row.
    case insert
    /// Replaces a row's mutable columns (gap, key, priority, pages, episode) by intent.
    case update

    /// Intent, room, gap, key, priority, origin commit, pages, episode.
    typealias Bindings = Parameters<[UInt8], RoomNid, GapID, [UInt8], GapPriority, Int64, Int64, Int64?>

    /// The SQL.
    var sql: StaticString {
        switch self {
        case .insert:
            """
            INSERT INTO notify_gap_work (intent_id, room_nid, gap_id, gap_key, priority, origin_commit, pages_done, episode)
            VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8)
            """
        case .update:
            """
            UPDATE notify_gap_work SET gap_id = ?3, gap_key = ?4, priority = ?5, pages_done = ?7, episode = ?8
            WHERE intent_id = ?1 AND room_nid = ?2 AND origin_commit = ?6
            """
        }
    }
    /// `notify`.
    var module: SchemaModuleID { .notify }
    /// Runs per gap change.
    var heat: StatementHeat { .hot }
}

/// Deletes gap work.
enum GapWorkDelete: StoreStatement {
    /// By intent.
    case byIntent

    /// The intent bytes.
    typealias Bindings = [UInt8]

    /// The SQL.
    var sql: StaticString { "DELETE FROM notify_gap_work WHERE intent_id = ?1" }
    /// `notify`.
    var module: SchemaModuleID { .notify }
    /// Runs when work ends.
    var heat: StatementHeat { .hot }
}
