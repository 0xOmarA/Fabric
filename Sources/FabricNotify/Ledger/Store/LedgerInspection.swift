package import FabricCore
package import FabricStore
package import FabricSync

/// Read-only views of the ledger's journal for the reconciler (W8.1), diagnostics and tests, over a reader snapshot.
///
/// ```swift
/// let candidates = try LedgerInspection.candidates(of: room, in: snapshot)
/// let live = try LedgerInspection.presented(in: snapshot).filter { $0.state == .pending || $0.state == .delivered }
/// ```
package enum LedgerInspection {
    /// The candidates of `room`, in subject order; empty for a room the store has not interned.
    package static func candidates(of room: RoomId, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> [LedgerCandidate] {
        guard case .interned(let nid) = try snapshot.lookup(room) else {
            return []
        }
        return try snapshot.query(InspectCandidatesQuery.ofRoom, nid).map(LedgerCandidate.init)
    }

    /// Every presented row, by decision.
    package static func presented(in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> [PresentedRow] {
        try snapshot.query(InspectPresentedQuery.all, NoBindings())
    }

    /// The request a live presented row carries.
    package static func request(of row: PresentedRow, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> PresentationRequest? {
        try PresentedPayload.request(of: row, in: snapshot)
    }

    /// Every catch-up episode.
    package static func episodes(in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> [LedgerEpisode] {
        try snapshot.query(InspectEpisodesQuery.all, NoBindings()).map(LedgerEpisode.init)
    }

    /// Every gap-work row.
    package static func gapWork(in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> [LedgerGapWork] {
        try snapshot.query(InspectGapWorkQuery.all, NoBindings()).map(LedgerGapWork.init)
    }

    /// A room's summary row.
    package static func summary(of room: RoomId, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> LedgerSummary? {
        guard case .interned(let nid) = try snapshot.lookup(room) else {
            return nil
        }
        return try snapshot.query(SummaryQuery.ofRoom, nid).first.map(LedgerSummary.init)
    }

    /// A room's horizon.
    package static func horizon(of room: RoomId, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> LedgerHorizon? {
        guard case .interned(let nid) = try snapshot.lookup(room) else {
            return nil
        }
        return try snapshot.query(HorizonQuery.ofRoom, nid).first.map(LedgerHorizon.init)
    }

    /// An alert's row.
    package static func alert(_ key: AlertKey, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> LedgerAlert? {
        try snapshot.query(AlertQuery.byKey, key.bytes).first.map(LedgerAlert.init)
    }

    /// A call's ring row.
    package static func ring(room: RoomId, callId: String, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> LedgerRing? {
        guard case .interned(let nid) = try snapshot.lookup(room) else {
            return nil
        }
        return try snapshot.query(RingQuery.byCall, Parameters(nid, callId)).first.map(LedgerRing.init)
    }

    /// The deadlines a new owner's `LedgerDeadlines` rebuilds from the store (PN 1.3.5): the waiting candidates
    /// (treated as expired, their arrival unknown), the open rings and the shown verification alerts.
    package static func pendingDeadlines(in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> [LedgerDeadline] {
        var deadlines: [LedgerDeadline] = []
        for row in try snapshot.query(InspectWaitingQuery.all, NoBindings()) {
            guard let event = row.event else {
                continue
            }
            deadlines.append(row.state == .awaitingContext ? .contextGrace(room: row.room, event: event) : .decryptionGrace(room: row.room, event: event))
        }
        for ring in try snapshot.query(OpenRingsQuery.all, NoBindings()) {
            deadlines.append(.ringEnd(room: ring.room, callId: ring.callId))
        }
        for alert in try snapshot.query(ShownExpiringAlertsQuery.all, NoBindings()) {
            deadlines.append(.alertExpiry(alert.key))
        }
        return deadlines
    }
}

/// One candidate as the inspection shows it.
package struct LedgerCandidate: Sendable, Equatable {
    /// The room.
    package let room: RoomNid
    /// The event, for timeline candidates.
    package let event: EventNid?
    /// The invite's membership epoch, for invite candidates.
    package let inviteEpoch: Int64?
    /// Which writer placed it.
    package let placement: PlacementSource
    /// The thread root, for thread candidates.
    package let threadRoot: EventNid?
    /// Live or catch-up.
    package let arrival: ArrivalClass
    /// Its catch-up episode.
    package let episode: Int64?
    /// Its state.
    package let state: CandidateState
    /// The summary generation counting it.
    package let summaryGeneration: Int64?
    /// The commit that created it.
    package let arrivalCommit: Int64

    /// The view of a row.
    init(_ row: CandidateRow) {
        room = row.room
        event = row.event
        inviteEpoch = row.source == .invite ? row.subject : nil
        placement = row.placement
        threadRoot = row.threadRoot
        arrival = row.arrival
        episode = row.episode
        state = row.state
        summaryGeneration = row.summary?.generation
        arrivalCommit = row.arrivalCommit
    }
}

/// One episode as the inspection shows it.
package struct LedgerEpisode: Sendable, Equatable {
    /// The episode.
    package let id: Int64
    /// The request's position digest.
    package let digest: [UInt8]
    /// Whether its final segment committed.
    package let response: EpisodeResponse
    /// Individual grants so far.
    package let individualUsed: Int64
    /// Whether its sound is spent.
    package let sound: EpisodeSound

    /// The view of a row.
    init(_ row: EpisodeRow) {
        id = row.id
        digest = row.digest
        response = row.response
        individualUsed = row.individualUsed
        sound = row.sound
    }
}

/// One gap-work row as the inspection shows it.
package struct LedgerGapWork: Sendable, Equatable {
    /// The intent's ID.
    package let intent: IntentID
    /// The room.
    package let room: RoomNid
    /// The gap.
    package let gap: GapID
    /// The priority.
    package let priority: GapPriority
    /// Pages done.
    package let pagesDone: Int64
    /// The episode.
    package let episode: Int64?

    /// The view of a row.
    init(_ row: GapWorkRow) {
        intent = row.intent
        room = row.room
        gap = row.gap
        priority = row.priority
        pagesDone = row.pagesDone
        episode = row.episode
    }
}

/// A room's summary as the inspection shows it.
package struct LedgerSummary: Sendable, Equatable {
    /// The current generation.
    package let generation: Int64
    /// Counted candidates.
    package let counted: Int64
    /// Of which highlights.
    package let highlights: Int64
    /// "More messages".
    package let more: MoreMessages
    /// Its state.
    package let state: SummaryState

    /// The view of a row.
    init(_ row: SummaryRow) {
        generation = row.generation
        counted = row.counted
        highlights = row.highlights
        more = row.more
        state = row.state
    }
}

/// A room's horizon as the inspection shows it.
package struct LedgerHorizon: Sendable, Equatable {
    /// The inclusive key.
    package let key: [UInt8]
    /// Why it is there.
    package let cause: HorizonCause
    /// The membership epoch it was set at.
    package let membershipEpoch: Int64

    /// The view of a row.
    init(_ row: HorizonRow) {
        key = row.key
        cause = row.cause
        membershipEpoch = row.membershipEpoch
    }
}

/// An alert as the inspection shows it.
package struct LedgerAlert: Sendable, Equatable {
    /// The current generation.
    package let generation: Int64
    /// Its state.
    package let state: AlertState
    /// When it was presented on the homeserver's clock.
    package let shownAt: ServerInstant

    /// The view of a row.
    init(_ row: AlertRow) {
        generation = row.generation
        state = row.state
        shownAt = row.shownAt
    }
}

/// A ring as the inspection shows it.
package struct LedgerRing: Sendable, Equatable {
    /// The invite.
    package let invite: EventNid
    /// The ring's end on the homeserver's clock, when known.
    package let endsAt: ServerInstant?
    /// Its state.
    package let state: RingState
    /// How it ended.
    package let outcome: RingOutcome?

    /// The view of a row.
    init(_ row: RingRow) {
        invite = row.invite
        switch row.end {
        case .at(let instant): endsAt = instant
        case .unknown: endsAt = nil
        }
        state = row.state
        outcome = row.outcome
    }
}

/// Reads a room's candidates.
enum InspectCandidatesQuery: StoreQuery {
    /// By room.
    case ofRoom

    /// The room.
    typealias Bindings = RoomNid
    /// The row.
    typealias Row = CandidateRow

    /// The SQL.
    var sql: StaticString {
        """
        SELECT room_nid, subject_nid, source, placement, thread_kind, thread_root_nid, stream_order, arrival_commit, arrival, episode,
               age_known, age_ms, state, presentation, summary_gen, summary_rev, reason
        FROM notify_candidate WHERE room_nid = ?1 ORDER BY subject_nid
        """
    }
    /// `notify`.
    var module: SchemaModuleID { .notify }
}

/// Reads the candidates waiting for decryption or context.
enum InspectWaitingQuery: StoreQuery {
    /// Every waiting candidate.
    case all

    /// No parameters.
    typealias Bindings = NoBindings
    /// The row.
    typealias Row = CandidateRow

    /// The SQL; served by `notify_candidate_waiting`, whose condition it repeats word for word (SQLite uses a partial
    /// index only for a query whose `WHERE` holds the index's own terms), so it reads the waiting candidates alone.
    var sql: StaticString {
        """
        SELECT room_nid, subject_nid, source, placement, thread_kind, thread_root_nid, stream_order, arrival_commit, arrival, episode,
               age_known, age_ms, state, presentation, summary_gen, summary_rev, reason
        FROM notify_candidate WHERE state IN (1, 2) AND source = 1
        """
    }
    /// `notify`.
    var module: SchemaModuleID { .notify }
}

/// Reads the shown placeholders.
enum ShownPlaceholdersQuery: StoreQuery {
    /// Every shown placeholder.
    case all

    /// No parameters.
    typealias Bindings = NoBindings
    /// The row.
    typealias Row = CandidateRow

    /// The SQL (4 is `CandidateState.placeholderShown.code`); walks the candidates once, when an owner takes over the
    /// placeholders whose update a previous owner held (`NotificationLedger.adoptHeldUpdates`).
    var sql: StaticString {
        """
        SELECT room_nid, subject_nid, source, placement, thread_kind, thread_root_nid, stream_order, arrival_commit, arrival, episode,
               age_known, age_ms, state, presentation, summary_gen, summary_rev, reason
        FROM notify_candidate WHERE state = 4 AND source = 1
        """
    }
    /// `notify`.
    var module: SchemaModuleID { .notify }
}

/// Reads every presented row.
enum InspectPresentedQuery: StoreQuery {
    /// By decision.
    case all

    /// No parameters.
    typealias Bindings = NoBindings
    /// The row.
    typealias Row = PresentedRow

    /// The SQL.
    var sql: StaticString {
        "SELECT identifier, lane, state, decision_seq, revision, added_revision, added_build, payload, reason FROM notify_presented ORDER BY decision_seq"
    }
    /// `notify`.
    var module: SchemaModuleID { .notify }
}

/// Reads every episode.
enum InspectEpisodesQuery: StoreQuery {
    /// By ID.
    case all

    /// No parameters.
    typealias Bindings = NoBindings
    /// The row.
    typealias Row = EpisodeRow

    /// The SQL.
    var sql: StaticString { "SELECT episode_id, since_digest, response, individual_used, sound FROM notify_episode ORDER BY episode_id" }
    /// `notify`.
    var module: SchemaModuleID { .notify }
}

/// Reads every gap-work row.
enum InspectGapWorkQuery: StoreQuery {
    /// By origin.
    case all

    /// No parameters.
    typealias Bindings = NoBindings
    /// The row.
    typealias Row = GapWorkRow

    /// The SQL.
    var sql: StaticString {
        "SELECT intent_id, room_nid, gap_id, gap_key, priority, origin_commit, pages_done, episode FROM notify_gap_work ORDER BY origin_commit"
    }
    /// `notify`.
    var module: SchemaModuleID { .notify }
}
