internal import FabricCore
internal import FabricStore

/// One `notify_candidate` row as the ledger reads and writes it (PN 1.7.1).
struct CandidateRow: Sendable, Equatable, SQLRowDecodable {
    /// The room.
    let room: RoomNid
    /// The subject: the event nid's value, or the invite's membership epoch.
    let subject: Int64
    /// What the subject is.
    let source: CandidateSource
    /// Which writer placed it (diagnostic).
    let placement: PlacementSource
    /// The thread root for thread candidates.
    let threadRoot: EventNid?
    /// The main-sequence key at placement (empty for invites).
    let order: [UInt8]
    /// The commit that created it.
    let arrivalCommit: Int64
    /// Live or catch-up.
    let arrival: ArrivalClass
    /// The catch-up episode it belongs to.
    let episode: Int64?
    /// The clamped age in milliseconds, when known.
    let ageMilliseconds: Int64?
    /// Its state.
    let state: CandidateState
    /// The summary generation and revision that count it, for summarised candidates.
    let summary: SummaryMembership?

    /// Decodes the columns of `CandidateQuery`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        room = try row.roomNid(0)
        subject = try row.int64(1)
        source = try row.code(CandidateSource.self, 2)
        placement = try row.code(PlacementSource.self, 3)
        let kind = try row.code(ThreadKind.self, 4)
        let root = try row.optionalInt64(5)
        switch (kind, root) {
        case (.main, nil): threadRoot = nil
        case (.thread, let value?):
            guard let nid = try? EventNid(value) else {
                throw row.failure(5, .outOfRange)
            }
            threadRoot = nid
        default: throw row.failure(4, .outOfRange)
        }
        order = try row.blob(6)
        arrivalCommit = try row.int64(7)
        arrival = try row.code(ArrivalClass.self, 8)
        episode = try row.optionalInt64(9)
        let ageKnown = try row.code(AgeKnowledge.self, 10)
        let age = try row.optionalInt64(11)
        switch (ageKnown, age) {
        case (.known, let value?): ageMilliseconds = value
        case (.notReportedByServer, nil): ageMilliseconds = nil
        default: throw row.failure(10, .outOfRange)
        }
        state = try CandidateState(code: try row.int64(12), presentation: try row.optionalInt64(13), reason: try row.optionalInt64(16))
        switch (try row.optionalInt64(14), try row.optionalInt64(15)) {
        case (let generation?, let revision?): summary = SummaryMembership(generation: generation, revision: revision)
        case (nil, nil): summary = nil
        default: throw row.failure(14, .outOfRange)
        }
    }

    /// A row from its parts.
    init(
        room: RoomNid, subject: Int64, source: CandidateSource, placement: PlacementSource, threadRoot: EventNid?, order: [UInt8],
        arrivalCommit: Int64, arrival: ArrivalClass, episode: Int64?, ageMilliseconds: Int64?, state: CandidateState, summary: SummaryMembership?
    ) {
        self.room = room
        self.subject = subject
        self.source = source
        self.placement = placement
        self.threadRoot = threadRoot
        self.order = order
        self.arrivalCommit = arrivalCommit
        self.arrival = arrival
        self.episode = episode
        self.ageMilliseconds = ageMilliseconds
        self.state = state
        self.summary = summary
    }

    /// The candidate's clamped age.
    var age: Knowledge<EventAge> {
        guard let ageMilliseconds else {
            return .unknown(.notReportedByServer)
        }
        return EventAge.atReceipt(reportedMilliseconds: ageMilliseconds, window: .unobserved)
    }

    /// The candidate's key.
    var key: CandidateKey {
        CandidateKey(room: room, subject: subject)
    }

    /// The event nid of a timeline candidate.
    var event: EventNid? {
        guard case .timeline = source else {
            return nil
        }
        return try? EventNid(subject)
    }

    /// The same row in another state (summary membership cleared unless the state is `summarised`).
    func with(state: CandidateState, summary: SummaryMembership? = nil) -> CandidateRow {
        CandidateRow(
            room: room, subject: subject, source: source, placement: placement, threadRoot: threadRoot, order: order,
            arrivalCommit: arrivalCommit, arrival: arrival, episode: episode, ageMilliseconds: ageMilliseconds, state: state,
            summary: state == .summarised ? summary : nil)
    }
}

/// The summary generation a summarised candidate joined and the revision of the summary's presented row whose
/// decision first counted it (`summary_gen`, `summary_rev`).
struct SummaryMembership: Sendable, Equatable {
    /// The generation.
    let generation: Int64
    /// The presented row's revision after the decision that counted it.
    let revision: Int64
}

/// Reads candidates.
enum CandidateQuery: StoreQuery {
    /// One candidate by room (as its integer value) and subject.
    case bySubject
    /// The `pendingCatchUp` candidates of one room of an episode (a final segment reads its response room by room).
    case pendingOfEpisodeRoom
    /// The summarised candidates of a room's generation.
    case ofSummaryGeneration

    /// Two integers, by case: room and subject, episode and room, room and generation.
    typealias Bindings = Parameters<Int64, Int64>
    /// The row.
    typealias Row = CandidateRow

    /// The SQL.
    var sql: StaticString {
        switch self {
        case .bySubject:
            """
            SELECT room_nid, subject_nid, source, placement, thread_kind, thread_root_nid, stream_order, arrival_commit, arrival, episode,
                   age_known, age_ms, state, presentation, summary_gen, summary_rev, reason
            FROM notify_candidate WHERE room_nid = ?1 AND subject_nid = ?2
            """
        case .pendingOfEpisodeRoom:
            """
            SELECT room_nid, subject_nid, source, placement, thread_kind, thread_root_nid, stream_order, arrival_commit, arrival, episode,
                   age_known, age_ms, state, presentation, summary_gen, summary_rev, reason
            FROM notify_candidate WHERE episode = ?1 AND room_nid = ?2 AND state = 3
            """
        case .ofSummaryGeneration:
            """
            SELECT room_nid, subject_nid, source, placement, thread_kind, thread_root_nid, stream_order, arrival_commit, arrival, episode,
                   age_known, age_ms, state, presentation, summary_gen, summary_rev, reason
            FROM notify_candidate WHERE room_nid = ?1 AND state = 6 AND summary_gen = ?2
            """
        }
    }
    /// `notify`.
    var module: SchemaModuleID { .notify }
    /// Runs per dirty room.
    var heat: StatementHeat { .hot }
}

/// Reads the open candidates of a room.
enum OpenCandidatesQuery: StoreQuery {
    /// Every open candidate of the room, in stream order.
    case ofRoom

    /// The room.
    typealias Bindings = RoomNid
    /// The row.
    typealias Row = CandidateRow

    /// The SQL; served by `notify_candidate_open`.
    var sql: StaticString {
        """
        SELECT room_nid, subject_nid, source, placement, thread_kind, thread_root_nid, stream_order, arrival_commit, arrival, episode,
               age_known, age_ms, state, presentation, summary_gen, summary_rev, reason
        FROM notify_candidate WHERE room_nid = ?1 AND state IN (1, 2, 3, 4, 5, 6) ORDER BY stream_order
        """
    }
    /// `notify`.
    var module: SchemaModuleID { .notify }
    /// Runs per dirty room.
    var heat: StatementHeat { .hot }
}

/// Counts an episode's individual grants in one room (per-room catch-up limit).
enum EpisodeRoomGrantsQuery: StoreQuery {
    /// Individual and placeholder presentations of an episode in a room, and the individual grants held for their
    /// senders' device lists (PN 1.7.6).
    case count

    /// Episode and room.
    typealias Bindings = Parameters<Int64, RoomNid>
    /// The count.
    typealias Row = Int64

    /// The SQL; served by `notify_candidate_episode`. A row with an episode is a catch-up candidate, and a catch-up
    /// candidate is `awaitingContext` (2) only while it holds an individual grant for its sender's device list.
    var sql: StaticString {
        "SELECT count(*) FROM notify_candidate WHERE episode = ?1 AND room_nid = ?2 AND (state = 2 OR (state IN (4, 5) AND presentation IN (1, 2)))"
    }
    /// `notify`.
    var module: SchemaModuleID { .notify }
    /// Runs per ranked room.
    var heat: StatementHeat { .hot }
}

/// Counts a room's live candidates waiting for decryption (the per-room cap of 50, PN 1.7.6).
enum AwaitingDecryptionQuery: StoreQuery {
    /// The waiting live candidates of a room, newest first, as subjects.
    case liveOfRoom

    /// The room.
    typealias Bindings = RoomNid
    /// The subject.
    typealias Row = Int64

    /// The SQL; served by `notify_candidate_open`.
    var sql: StaticString {
        "SELECT subject_nid FROM notify_candidate WHERE room_nid = ?1 AND state = 1 AND arrival = 1 ORDER BY stream_order DESC"
    }
    /// `notify`.
    var module: SchemaModuleID { .notify }
    /// Runs when a live undecryptable candidate is added.
    var heat: StatementHeat { .hot }
}

/// Writes candidates.
enum CandidateWrite: StoreStatement {
    /// Inserts a new candidate; a second placement of one subject is a broken invariant and fails the insert.
    case insert

    /// Every column.
    typealias Bindings = Parameters<
        RoomNid, Int64, CandidateSource, PlacementSource, ThreadKind, Int64?, [UInt8], Int64, ArrivalClass, Int64?, AgeKnowledge, Int64?, Int64,
        Int64?, Int64?, Int64?, Int64?
    >

    /// The SQL.
    var sql: StaticString {
        """
        INSERT INTO notify_candidate (room_nid, subject_nid, source, placement, thread_kind, thread_root_nid, stream_order, arrival_commit,
                                      arrival, episode, age_known, age_ms, state, presentation, summary_gen, summary_rev, reason)
        VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11, ?12, ?13, ?14, ?15, ?16, ?17)
        """
    }
    /// `notify`.
    var module: SchemaModuleID { .notify }
    /// Runs per candidate.
    var heat: StatementHeat { .hot }
}

/// Changes a candidate's state.
enum CandidateStateWrite: StoreStatement {
    /// State, presentation, summary membership and reason of one candidate.
    case update

    /// State columns, then room and subject.
    typealias Bindings = Parameters<Int64, Int64?, Int64?, Int64?, Int64?, RoomNid, Int64>

    /// The SQL.
    var sql: StaticString {
        """
        UPDATE notify_candidate SET state = ?1, presentation = ?2, summary_gen = ?3, summary_rev = ?4, reason = ?5
        WHERE room_nid = ?6 AND subject_nid = ?7
        """
    }
    /// `notify`.
    var module: SchemaModuleID { .notify }
    /// Runs per decision.
    var heat: StatementHeat { .hot }
}

/// Stores a candidate row with the effect every ledger write has.
enum CandidateStore {
    /// The effect of every ledger write: `notificationLedger` at the room.
    static func effect(_ room: RoomId) -> StatementEffect {
        .changes([.notificationLedger: [.room(room)]])
    }

    /// Inserts `row`, logging it when it is never to be shown (`NotificationLog.decided`).
    static func insert(_ row: CandidateRow, roomId: RoomId, in txn: inout WriteTransaction) throws(StoreFailure) {
        let age: AgeKnowledge = row.ageMilliseconds == nil ? .notReportedByServer : .known
        try txn.execute(
            CandidateWrite.insert,
            Parameters(
                row.room, row.subject, row.source, row.placement, row.threadRoot == nil ? ThreadKind.main : .thread, row.threadRoot?.value, row.order,
                row.arrivalCommit, row.arrival, row.episode, age, row.ageMilliseconds, row.state.code, row.state.presentationColumn?.rawValue,
                row.summary?.generation, row.summary?.revision, row.state.reasonColumn),
            effect: effect(roomId))
        NotificationLog.decided(row, roomId: roomId)
    }

    /// Records that candidate `key` joined a summary generation: its state becomes `summarised` with `membership`.
    static func summarise(_ key: CandidateKey, membership: SummaryMembership, roomId: RoomId, in txn: inout WriteTransaction) throws(StoreFailure) {
        let state = CandidateState.summarised
        try txn.execute(
            CandidateStateWrite.update,
            Parameters(state.code, state.presentationColumn?.rawValue, membership.generation, membership.revision, state.reasonColumn, key.room, key.subject),
            effect: effect(roomId))
    }

    /// Writes the state of `row`, logging it when it is never to be shown or was taken back (`NotificationLog.decided`).
    static func update(_ row: CandidateRow, roomId: RoomId, in txn: inout WriteTransaction) throws(StoreFailure) {
        try txn.execute(
            CandidateStateWrite.update,
            Parameters(
                row.state.code, row.state.presentationColumn?.rawValue, row.summary?.generation, row.summary?.revision, row.state.reasonColumn,
                row.room, row.subject),
            effect: effect(roomId))
        NotificationLog.decided(row, roomId: roomId)
    }
}
