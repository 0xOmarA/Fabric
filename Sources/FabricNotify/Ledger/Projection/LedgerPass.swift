internal import FabricCore
internal import FabricPush
internal import FabricStore
internal import FabricSync
internal import FabricVoIP

/// One ledger transaction (PN 1.7.4): what the transaction is, the account's facts read once, the decisions on
/// presented rows, and the presents collected until the end so that the transaction's live presents share one
/// sound and the ring lane goes first.
///
/// Rooms are processed in room order; each room's work is horizons, candidates of its new placements, the
/// re-evaluations its marks ask for, the reductions, rings and gaps. Then the account-wide steps run: the catch-up
/// ranking of a final segment or a fetched page, summaries, and the presents.
struct LedgerPass {
    /// The configuration.
    let configuration: LedgerConfiguration
    /// The owner's memory.
    let memory: LedgerMemory
    /// What the transaction is.
    let origin: LedgerOrigin
    /// The commit being built.
    let commit: Int64
    /// The writer's clock reading at `BEGIN`.
    let now: ContinuousClock.Instant
    /// When the response this transaction applies was received.
    let receivedAt: ContinuousClock.Instant
    /// The attention facts read at `BEGIN`.
    let attention: AttentionFacts
    /// The account's state row.
    let state: LedgerStateRow
    /// The content builder at the account's privacy level.
    let builder: NotificationContentBuilder
    /// The push rules and ignored users.
    let account: AccountPushFacts
    /// The user's integer, when interned.
    let own: UserNid?
    /// The catch-up episode of a sync response, when the response opens or continues one.
    var episode: EpisodeContext?
    /// The decisions on presented rows.
    var decisions: PresentedDecisions
    /// Presents waiting for the sound decision.
    var drafts: [PresentDraft] = []
    /// Catch-up candidates of a fetched placement (gap-fill or other page), ranked at the end.
    var fetchedCatchUp: [FetchedCatchUp] = []
    /// For a gap-fill page, the episode of the work row each room's page drew on (PN 1.7.5 "Gap-fill pages").
    var pageEpisodes: [RoomNid: Int64] = [:]
    /// The rooms whose horizon this transaction raised to an own join an earlier transaction placed, which an own member
    /// event this transaction placed right before it classified (PN 1.7.3): a gap-fill page that reached the join.
    var lateJoins: Set<RoomNid> = []
    /// Episodes that may have lost their last gap work in this transaction, deleted at its end once ended.
    var episodesToEnd: Set<Int64> = []
    /// Summary changes, written at the end.
    var summaries = SummaryBook()
    /// Push context per room, read once per transaction.
    var roomFacts: [RoomNid: RoomPushFacts] = [:]
    /// The call records the call-state projection changed in this transaction, by invite.
    let callChanges: [EventId: CallRecordChange]
    /// What intake learned of each new candidate's event for the arrival journal (agent access 8.2), by event integer.
    var arrivalReadings: [Int64: ArrivalReading] = [:]
    /// Whether the journal holds a row waiting for its highlight: read once when a candidate first settles in the pass,
    /// set whenever the pass writes such a row.
    var journalHoldsPending: Bool?

    /// Prepares a pass: creates the state rows on first use and reads the account's facts.
    init(
        configuration: LedgerConfiguration, memory: LedgerMemory, origin: CommitOrigin, context: CommitContext, in txn: inout WriteTransaction
    ) throws(StoreFailure) {
        try txn.execute(LedgerStateCreate.state, StoreTag(storeID: try txn.storeMeta().storeID.bytes).rawValue, effect: .bookkeeping)
        try txn.execute(LedgerPrefsCreate.defaults, NoBindings(), effect: .bookkeeping)
        guard let state = try txn.query(LedgerStateQuery.current, NoBindings()).first else {
            throw .constraint(ConstraintName(kind: .storeInvariant, detail: "notify_state missing after creation"))
        }
        self.configuration = configuration
        self.memory = memory
        self.origin = LedgerOrigin(origin)
        commit = try txn.query(LedgerPendingCommitQuery.next, NoBindings()).first ?? 1
        now = context.now
        receivedAt = context.receivedAt
        attention = context.attention
        self.state = state.posting(configuration.posting)
        builder = NotificationContentBuilder(
            account: configuration.accountKey, user: configuration.account, storeTag: state.storeTag, privacy: state.privacy,
            vocabulary: configuration.vocabulary)
        account = try AccountPushFacts.read(account: configuration.account, in: txn)
        own =
            switch try txn.lookup(configuration.account) {
            case .interned(let nid): nid
            case .notInterned: nil
            }
        decisions = PresentedDecisions(next: state.nextDecisionSeq)
        callChanges = Dictionary(
            try CallStateReader(ownUser: configuration.account).changes(in: txn).map { change in
                switch change {
                case .updated(let record): (record.invite, change)
                case .removed(_, let invite): (invite, change)
                }
            }, uniquingKeysWith: { _, latest in latest })
        episode = try EpisodeContext.open(for: self.origin, in: &txn)
    }

    /// Runs the transaction's steps over `dirty`.
    mutating func run(_ dirty: DirtySet, in txn: inout WriteTransaction) throws(StoreFailure) {
        let marks = LedgerMarks(dirty)
        for room in marks.rooms {
            try self.room(room, marks: marks, in: &txn)
        }
        try reevaluateAfterTrust(marks.trust, in: &txn)
        if marks.ignoredUsersChanged {
            try withdrawIgnoredSenders(in: &txn)
            try withdrawHiddenInvites(in: &txn)
        }
        try finishCatchUp(in: &txn)
        try finish(in: &txn)
    }

    /// Writes summaries, the collected presents with their sounds, the episode and the decision counter.
    mutating func finish(in txn: inout WriteTransaction) throws(StoreFailure) {
        let book = summaries
        summaries = SummaryBook()
        try book.flush(pass: &self, in: &txn)
        try flushDrafts(in: &txn)
        try episode?.store(in: &txn)
        for ended in episodesToEnd.sorted() {
            try txn.execute(EpisodeDelete.ifEnded, ended, effect: .changes([.notificationLedger: [.account]]))
        }
        try decisions.finish(in: &txn)
    }

    /// The push context of `room`, read once per transaction.
    mutating func facts(of room: RoomNid, in txn: borrowing WriteTransaction) throws(StoreFailure) -> RoomPushFacts {
        if let known = roomFacts[room] {
            return known
        }
        let read = try RoomPushFacts.read(room: room, account: configuration.account, own: own, in: txn)
        roomFacts[room] = read
        return read
    }

    /// The evidence a placement in this transaction carries for an event (PN 1.3.4); a rebuild's missing candidate
    /// is always catch-up, so a repair can surface a missed notification only quietly, never as a live alert.
    func evidence(for event: StoredEvent) -> PlacementEvidence {
        switch origin {
        case .stream(let window, _, _, _):
            let age = StoredAge.of(event, window: window)
            return PlacementEvidence(arrival: ArrivalClassifier.classify(.stream(window, age), liveBound: ArrivalClassifier.liveBound), age: age)
        case .job(let name) where name == LedgerAudit.rebuildJob:
            return PlacementEvidence(arrival: .catchUp, age: StoredAge.of(event, window: .unobserved))
        case .initialSkeleton, .gapFillPage, .visibleGap, .otherPagination, .unignoreRefetch, .job, .other:
            let age = StoredAge.of(event, window: .unobserved)
            return PlacementEvidence(arrival: ArrivalClassifier.classify(.fetched(age), liveBound: ArrivalClassifier.liveBound), age: age)
        }
    }

    /// Adds a present for the end of the transaction.
    mutating func draft(_ request: PresentationRequest, lane: PresentLane, claim: SoundClaim) {
        drafts.append(PresentDraft(request: request, lane: lane, claim: claim))
    }

    /// Presents the drafts: rings first with their sound; among the transaction's live message presents at most one
    /// sounds (a highlight with sound first, then any other sound), whatever the episode's sound state, so a live
    /// present of a later segment is never silenced by earlier catch-up presents; catch-up presents sound only
    /// through the episode's one sound (PN 1.7.4 step 9). A sounding live present of an episode's response spends
    /// the episode's sound. A held catch-up grant posted after its response keeps the episode's sound its ranking gave
    /// it, unless another present of the transaction sounds; of several, only the first sounds.
    ///
    /// The transaction can hold more than one pass (the ledger's, then the alert sources' for a verification request
    /// that arrived in the same sync batch), so a pass whose transaction already presented a sounding live present
    /// keeps its own live presents silent, and records its sounding present for the passes after it.
    private mutating func flushDrafts(in txn: inout WriteTransaction) throws(StoreFailure) {
        let earlier = try earlierLiveSound(in: txn)
        let soundingLive = earlier == nil ? soundingLiveDraft() : nil
        if soundingLive != nil {
            episode?.spendSound()
        }
        var record = earlier
        var heldGrantSounds = earlier == nil && soundingLive == nil && !drafts.contains { $0.claim.soundsWithTheEpisode }
        let ordered = drafts.indices.filter { drafts[$0].lane == .ringing } + drafts.indices.filter { drafts[$0].lane == .messages }
        for index in ordered {
            let draft = drafts[index]
            let sound: NotificationSound
            switch draft.claim {
            case .ring: sound = .ring
            case .live(_, let tweak): sound = index == soundingLive ? NotificationSound(tweak) : .none
            case .catchUp(.sounds, let tweak): sound = NotificationSound(tweak)
            case .heldGrant(let tweak):
                sound = heldGrantSounds ? NotificationSound(tweak) : .none
                heldGrantSounds = heldGrantSounds && sound == .none
            case .catchUp(.silent, _), .silent: sound = .none
            }
            let decision = decisions.next
            let presented = try decisions.present(draft.request.with(sound: sound, interruption: draft.request.interruption), lane: draft.lane, in: &txn)
            if index == soundingLive, presented != nil {
                record = LiveSoundRecord(commit: commit, identifier: draft.request.identifier, decisionSeq: decision)
            }
        }
        memory.recordLiveSound(record)
        drafts = []
    }

    /// The live draft that takes the sound when this pass decides it: a highlight with sound first, then the first
    /// other draft with sound.
    private func soundingLiveDraft() -> Int? {
        let live = drafts.indices.filter { index in
            if case .live(_, let sound) = drafts[index].claim {
                return sound != .none
            }
            return false
        }
        return live.min { lhs, rhs in
            guard case .live(let left, _) = drafts[lhs].claim, case .live(let right, _) = drafts[rhs].claim, left != right else {
                return lhs < rhs
            }
            return left == .highlight
        }
    }

    /// The sounding live present an earlier pass of this transaction recorded, when its row is still the one that
    /// present wrote (same decision number); a record of a rolled-back transaction, or of a present a later decision
    /// of this transaction withdrew, finds no such row.
    private func earlierLiveSound(in txn: borrowing WriteTransaction) throws(StoreFailure) -> LiveSoundRecord? {
        guard let recorded = memory.liveSound(in: commit),
            let row = try txn.query(PresentedQuery.byIdentifier, recorded.identifier.rawValue).first, row.decisionSeq == recorded.decisionSeq
        else {
            return nil
        }
        return recorded
    }
}

/// What a transaction is, as the ledger classifies placements (PN 1.3.4, 1.7.5).
enum LedgerOrigin: Sendable, Equatable {
    /// The skeleton of a new store: establishes horizons, nothing notifies.
    case initialSkeleton
    /// A sync segment (a skeleton after a continuity loss counts as unobserved), with its segment and position.
    case stream(window: ObservationWindow, segment: BatchSegment, position: SyncPositionDigest, request: StreamRequest)
    /// A notification gap-fill page.
    case gapFillPage
    /// A page the user paginated into a visible gap of `room`.
    case visibleGap(RoomId)
    /// Any other pagination page, island or relations page.
    case otherPagination
    /// A page of the events the server withheld while the account ignored their sender (`sync.unignoreRefetch`).
    case unignoreRefetch
    /// A deferred job's chunk (bootstrap chunks, the ledger's own deadlines).
    case job(JobName)
    /// Commands, intents, ownership.
    case other

    /// The classification of a commit origin.
    init(_ origin: CommitOrigin) {
        switch origin {
        case .syncBatch(_, .skeleton(.initialLogin), _, _): self = .initialSkeleton
        case .syncBatch(_, .skeleton(.afterContinuityLoss), let segment, let position):
            self = .stream(window: .unobserved, segment: segment, position: position, request: .skeletonAfterContinuityLoss)
        case .syncBatch(_, .incremental(let window), let segment, let position):
            self = .stream(window: window, segment: segment, position: position, request: .incremental)
        case .pagination(_, .notificationGapFill): self = .gapFillPage
        case .pagination(_, .visibleGap(let room)): self = .visibleGap(room)
        case .pagination(_, .unreadPrefetch), .pagination(_, .searchBackfill), .pagination(_, .focus): self = .otherPagination
        case .pagination(_, .unignoreRefetch): self = .unignoreRefetch
        case .job(let name, _): self = .job(name)
        case .commandImport, .intent, .ownership, .otherProcess: self = .other
        }
    }

    /// The diagnostic placement source of a candidate placed in this transaction.
    var placement: PlacementSource {
        switch self {
        case .initialSkeleton, .stream: .stream
        case .gapFillPage: .notificationGapFill
        case .visibleGap, .otherPagination, .unignoreRefetch: .pagination
        case .job: .bootstrap
        case .other: .islandMerge
        }
    }

    /// Whether this transaction is a segment of an incremental sync response, the live stream: the one way a message an
    /// unignored user sent while ignored can never arrive (it is older than `since`), so `UnignoredSenders` is asked of
    /// every other placement.
    var isIncrementalStream: Bool {
        if case .stream(_, _, _, .incremental) = self {
            return true
        }
        return false
    }

    /// Whether this transaction advances the sync position (`BatchSegment.final`).
    var isFinalSegment: Bool {
        if case .stream(_, .final, _, _) = self {
            return true
        }
        return false
    }
}

/// Which request a sync segment answers.
enum StreamRequest: Sendable, Equatable {
    /// A request carrying `since`.
    case incremental
    /// A skeleton after a continuity loss.
    case skeletonAfterContinuityLoss
}

/// How long one placed event waited, and its class.
struct PlacementEvidence: Sendable, Equatable {
    /// Live or catch-up.
    let arrival: ArrivalClass
    /// The clamped age at receipt.
    let age: Knowledge<EventAge>
}

/// A present collected until the end of the transaction.
struct PresentDraft {
    /// The request (its sound is decided at the end).
    let request: PresentationRequest
    /// The lane.
    let lane: PresentLane
    /// What sound the present may take.
    let claim: SoundClaim
}

/// The sound a present may take (PN 1.7.4 step 9).
enum SoundClaim: Sendable, Equatable {
    /// A ring: always the ring sound.
    case ring
    /// A live present: competes for the transaction's one sound.
    case live(HighlightTweak, SoundTweak)
    /// A catch-up present: sounds only with the episode's grant.
    case catchUp(GrantSound, SoundTweak)
    /// A catch-up present that held the episode's sound for its sender's device list (PN 1.7.6): it sounds unless a
    /// live present, a catch-up present or another held grant of the transaction sounds.
    case heldGrant(SoundTweak)

    /// Whether it is a catch-up present granted its episode's sound with a sound to play.
    var soundsWithTheEpisode: Bool {
        guard case .catchUp(.sounds, let tweak) = self else {
            return false
        }
        return tweak != .none
    }
    /// Never sounds.
    case silent
}

/// A catch-up candidate of a fetched placement, ranked by the page rules at the end of the transaction.
struct FetchedCatchUp {
    /// The candidate's row, already stored as `pendingCatchUp`.
    let row: CandidateRow
    /// The room.
    let roomId: RoomId
    /// The ranking view.
    let candidate: CatchUpCandidate
}

/// A message sound from a push sound tweak: `default` and any other name play the standard sound; only rings use
/// Fabric's ring (PN 1.6.1 `SoundTweak.named` is presented as `standard`).
extension NotificationSound {
    /// The sound of `tweak` for a message present.
    init(_ tweak: SoundTweak) {
        switch tweak {
        case .none: self = .none
        case .standard, .ring, .named: self = .standard
        }
    }
}

/// Reads the commit being built.
enum LedgerPendingCommitQuery: StoreQuery {
    /// `commit_seq + 1`.
    case next

    /// No parameters.
    typealias Bindings = NoBindings
    /// The commit.
    typealias Row = Int64

    /// The SQL; the writer advances `commit_seq` by one when this transaction commits.
    var sql: StaticString { "SELECT commit_seq + 1 FROM store_meta WHERE id = 1" }
    /// `notify`, reading FabricStore's counter.
    var module: SchemaModuleID { .notify }
    /// Once per ledger transaction.
    var heat: StatementHeat { .hot }
}
