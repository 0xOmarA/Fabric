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
/// Runs per summarised decision.
enum SummaryQuery {
    /// Binds the room.
    static let ofRoom: some HotQuery<RoomNid, SummaryRow> = NotifyModule.hotQuery(
        "SELECT room_nid, generation, counted, highlights, more, state FROM notify_summary WHERE room_nid = ?1"
    )
}

/// Writes a room's summary row.
/// Runs per summarised decision.
enum SummaryWrite {
    /// Inserts or replaces the row.
    /// Every column.
    static let upsert: some HotStatement<Parameters<RoomNid, Int64, Int64, Int64, MoreMessages, SummaryState>> = NotifyModule.hotStatement(
        """
        INSERT INTO notify_summary (room_nid, generation, counted, highlights, more, state) VALUES (?1, ?2, ?3, ?4, ?5, ?6)
        ON CONFLICT (room_nid) DO UPDATE SET generation = excluded.generation, counted = excluded.counted,
          highlights = excluded.highlights, more = excluded.more, state = excluded.state
        """
    )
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
/// Once per sync segment of an episode.
enum EpisodeQuery {
    /// Binds the digest bytes.
    static let byDigest: some HotQuery<[UInt8], EpisodeRow> = NotifyModule.hotQuery(
        "SELECT episode_id, since_digest, response, individual_used, sound FROM notify_episode WHERE since_digest = ?1"
    )
}

/// Reads one episode, or the applying ones.
/// Once per final segment.
enum EpisodeByIdQuery: StoreQuery, NotifyStatement, HotStatement {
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
}

/// Writes episodes.
enum EpisodeWrite {
    /// Opens a new episode.
    /// Digest.
    static let insert: some StoreStatement<[UInt8]> = NotifyModule.statement(
        "INSERT INTO notify_episode (since_digest, response, individual_used, sound) VALUES (?1, 1, 0, 1)"
    )
}

/// Updates an episode.
/// Once per decision of an episode.
enum EpisodeUpdate {
    /// Response, individual grants and sound.
    /// Response, used, sound, ID.
    static let progress: some HotStatement<Parameters<EpisodeResponse, Int64, EpisodeSound, Int64>> = NotifyModule.hotStatement(
        "UPDATE notify_episode SET response = ?1, individual_used = ?2, sound = ?3 WHERE episode_id = ?4"
    )
}

/// Deletes an episode that is applied and has no gap work (PN 1.7.5: every episode ends).
/// Runs when an episode may have ended.
enum EpisodeDelete {
    /// The episode, only when applied and no work row carries it.
    /// Binds the episode ID.
    static let ifEnded: some HotStatement<Int64> = NotifyModule.hotStatement(
        """
        DELETE FROM notify_episode WHERE episode_id = ?1 AND response = 2
          AND NOT EXISTS (SELECT 1 FROM notify_gap_work WHERE episode = ?1)
        """
    )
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
/// Runs per dirty room with timeline marks.
enum GapWorkQuery {
    /// Binds the room.
    /// Served by the `UNIQUE (room_nid, gap_id)` index.
    static let ofRoom: some HotQuery<RoomNid, GapWorkRow> = NotifyModule.hotQuery(
        """
        SELECT intent_id, room_nid, gap_id, gap_key, priority, origin_commit, pages_done, episode FROM notify_gap_work WHERE room_nid = ?1
        """
    )
}

/// Reads gap work by its intent.
/// Runs before every gap-fill page.
enum GapWorkByIntentQuery {
    /// The row whose `intent_id` is the parameter (`GapFillWorkSource.assignment(for:)`).
    /// Binds the intent bytes.
    /// Served by the primary key.
    static let byIntent: some HotQuery<[UInt8], GapWorkRow> = NotifyModule.hotQuery(
        """
        SELECT intent_id, room_nid, gap_id, gap_key, priority, origin_commit, pages_done, episode FROM notify_gap_work WHERE intent_id = ?1
        """
    )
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
/// Runs in every engine scheduling snapshot while gap fills are live.
enum GapWorkOrderQuery {
    /// Every row's intent, most urgent priority first, then the oldest origin commit, then the intent ID.
    /// Reads the whole table, one row per gap that may still hide notifications.
    static let byUrgency: some HotQuery<NoBindings, GapWorkIntent> = NotifyModule.hotQuery(
        """
        SELECT intent_id FROM notify_gap_work ORDER BY priority, origin_commit, intent_id
        """
    )
}

/// Gap IDs only, for the history scheduler's snapshot.
enum ScheduledGaps: StoreQuery, NotifyStatement, HotStatement {
    case all
    typealias Bindings = NoBindings
    struct Row: Sendable, SQLRowDecodable {
        let gap: GapID
        init(row: borrowing RowCursor) throws(StoreFailure) { gap = try row.gapID(0) }
    }
    var sql: StaticString { "SELECT gap_id FROM notify_gap_work" }
}

/// Writes gap work.
/// Runs per gap change.
enum GapWorkWrite: NotifyStatement, HotStatement {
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
}

/// Deletes gap work.
/// Runs when work ends.
enum GapWorkDelete {
    /// Binds the intent bytes.
    static let byIntent: some HotStatement<[UInt8]> = NotifyModule.hotStatement("DELETE FROM notify_gap_work WHERE intent_id = ?1")
}
