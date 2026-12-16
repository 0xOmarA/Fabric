package import FabricCore
package import FabricRichText
package import FabricStore
package import FabricSync
internal import Synchronization

/// The notification ledger (PN 1.7): the backbone projection at the `crossRoom` stage that turns placements,
/// decryptions, receipts, redactions, membership, rules, call state and quarantines into notification decisions
/// and the presented rows the owner's reconciler makes the operating system match.
///
/// It runs inside the transaction that changed its inputs, after every earlier stage; it never awaits, never
/// calls the network and never posts. What should be visible is therefore a function of committed state, and a
/// wakeup only makes the reconciler run sooner (C1, N1). An event becomes a candidate exactly once, in the
/// transaction that first places it in its room's main sequence at or above the room's horizon, whatever the
/// writer (PN 1.7.3); `PN 1.7.4`'s steps run per dirty room, then the account's catch-up ranking, summaries and
/// the presents with their one sound.
///
/// Inputs beyond backbone 2.3's list (change record CR-W7-6): `accountData` (an ignored sender withdraws),
/// `roomState` (missing push context arrives), and `health` (a quarantined delta raises its alert).
///
/// Work that is an intent (the notification gap fill of a placed gap, the state fetch of an undetermined
/// evaluation) is not created here: creating an intent marks `outgoing`, an input of earlier stages, which a
/// projection may not mark (backbone 2.3, `StoreFailure.projectionOrder`). The ledger writes the durable work
/// row and a mark of `NotifyWorkJob` in the same transaction; the job creates the intent with the work row's own
/// ID (change record CR-W7-6).
///
/// ```swift
/// let ledger = NotificationLedger(configuration: LedgerConfiguration(account: me, accountKey: key, plaintext: payloads,
///                                                                    authenticity: StoredMessageAuthenticity(device: own),
///                                                                    homeserverClock: clock, vocabulary: words))
/// let registry = try ProjectionRegistry([relations, summary, counts, calls, ledger])
/// ```
package struct NotificationLedger: Projection {
    /// `NotificationLedger`.
    package static let name = ProjectionName("NotificationLedger")
    /// Cross-room.
    package static let stage = ProjectionStage.crossRoom
    /// Backbone 2.3's inputs plus `accountData`, `roomState` and `health`.
    package static let inputs: Set<InputKind> = [
        .timeline, .decryption, .receipts, .redactions, .pushRules, .membership, .callState, .summary, .unreadCounts, .trust, .outgoing,
        .accountData, .roomState, .health, .relations,
    ]
    /// Notification ledger operations.
    package static let output = InputKind.notificationLedger

    /// What the ledger is configured with.
    package let configuration: LedgerConfiguration
    /// The lease-scoped memory of this owner (arrival instants of live candidates).
    package let memory: LedgerMemory

    /// Whether this account composition projects Activity alongside the independent desktop ledger.
    private let projectsActivity: Bool

    /// A ledger with `configuration` and fresh memory (a new owner remembers nothing of the previous one).
    package init(configuration: LedgerConfiguration, memory: LedgerMemory = LedgerMemory(), projectsActivity: Bool = false) {
        self.configuration = configuration
        self.memory = memory
        self.projectsActivity = projectsActivity
    }

    /// Decides for the dirty scopes (PN 1.7.4). A catch-up segment (one whose pass opens or continues an episode)
    /// reaches `notify.everyCatchUpApply` before its decisions (PN 4.3, PN-S59); an armed `fail` rule rolls the
    /// segment's transaction back.
    package func apply(_ dirty: DirtySet, in txn: inout WriteTransaction) throws(StoreFailure) {
        var pass = try LedgerPass(configuration: configuration, memory: memory, origin: txn.origin, context: txn.context, in: &txn)
        if pass.episode != nil {
            try NotifyCrashPoints.reach(NotifyCrashPoints.everyCatchUpApply)
        }
        try pass.run(dirty, in: &txn)
        if projectsActivity {
            try ActivityIntake.apply(configuration: configuration, account: pass.account, dirty: dirty, in: &txn)
            try ActivityReply.update(dirty, in: &txn)
        }
    }

    /// Repairs the derived layer of a scope's room: inserts the candidates the decision journal is missing, as a
    /// fetched placement would have decided them, and applies the reductions (PN 1.7.11).
    package func rebuild(_ scope: DirtyScope, in txn: inout WriteTransaction) throws(StoreFailure) {
        guard case .inside(let room) = scope.room else {
            return
        }
        var pass = try LedgerPass(configuration: configuration, memory: memory, origin: .job(LedgerAudit.rebuildJob, .random()), context: txn.context, in: &txn)
        try pass.rebuild(room: room, in: &txn)
    }

    /// The digest of what the journal must hold for the scope's room: every event placed in main at or above the
    /// horizon and not sent by the user, within the retention window (PN 1.7.11).
    package func digest(_ scope: DirtyScope, from snapshot: borrowing ReadTransaction) throws(StoreFailure) -> ProjectionDigest {
        try LedgerAudit.expected(scope, account: configuration.account, in: snapshot)
    }

    /// The digest of the candidates the journal holds for the scope's room, within the same window.
    package func storedDigest(_ scope: DirtyScope, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> ProjectionDigest {
        try LedgerAudit.stored(scope, in: snapshot)
    }

    /// The deadlines this owner's `LedgerDeadlines` keeps (PN 1.3.5): the store's waiting candidates, open rings and
    /// shown alerts (`LedgerInspection.pendingDeadlines`), and the update graces of the placeholders whose update this
    /// owner holds for their senders' device lists (PN 1.7.6).
    package func pendingDeadlines(in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> [LedgerDeadline] {
        let held = memory.heldUpdates.compactMap { key in
            (try? EventNid(key.subject)).map { LedgerDeadline.updateGrace(room: key.room, event: $0) }
        }
        return try LedgerInspection.pendingDeadlines(in: snapshot) + held
    }

    /// Takes over the placeholders a previous owner left holding their update (PN 1.7.6), once per lease before the
    /// first deadline: a shown placeholder whose event decrypted is one whose update waits for its sender's device
    /// list, since every other decryption updates or withdraws it in its own transaction. Their graces restart, and a
    /// settled list releases them as it does this owner's own.
    package func adoptHeldUpdates(in snapshot: borrowing ReadTransaction) throws(StoreFailure) {
        for row in try snapshot.query(LedgerInspectionSQL.shownPlaceholders, NoBindings()) {
            guard let event = row.event, case .decrypted = try configuration.plaintext.plaintext(of: event, in: snapshot) else {
                continue
            }
            memory.holdUpdate(row.key)
        }
    }
}

/// What a ledger is built with.
package struct LedgerConfiguration: Sendable {
    /// Decoding shared by consecutive ledger transactions for this account.
    let pushRules = StoredPushRules()
    /// The account's user.
    package let account: UserId
    /// The account's key (in every identifier).
    package let accountKey: AccountKey
    /// Decrypted payloads of encrypted events (EI's reader through DC's adapter).
    package let plaintext: any RelationPlaintextSource
    /// The authenticity of decrypted messages (EI's stored results evaluated by `TrustGraph`), for the exceptions of a
    /// message notification's text (PN 1.7.10, CR-W7-22).
    package let authenticity: any MessageAuthenticitySource
    /// The homeserver's clock (ring ends, alert generations, PN 1.9, 1.7.3).
    package let homeserverClock: any HomeserverClock
    /// The words previews insert for spoilers and structure.
    package let vocabulary: ProjectionVocabulary
    /// The catch-up limits.
    package let policy: CatchUpPolicy
    /// The account's variant of DC's work, which words a guest's refused Accept (PN 1.3.7).
    package let profile: AccessProfile
    /// Whether a ring can be answered and declined (ES 1.4.7): a guest not offered calls gets "Call from" instead.
    package let incomingCalls: any IncomingCallOffer
    /// How the owner posts (agent access 2.4): `silent` decides every candidate as delivery off.
    package let posting: PostingProfile
    /// Agent access's arrival journal (agent access 8.2), which the pass writes with the ledger's own eligibility: the
    /// placements at or above the horizon, the gaps placed there with the journal's own gap work, the settle rows of
    /// late decryptions, and the highlight decisions it makes late.
    package let arrivals: ArrivalJournal
    /// The census of the composition that registers the ledger (backbone 6.4), where a catch-up ranking meters the views
    /// it keeps (`notify.rankerViews`).
    package let census: ResourceCensus

    /// A configuration from its parts; a full account's unless `profile` and `incomingCalls` say otherwise, recording no
    /// arrival unless `arrivals` does. A composition passes its own `census`; the default is a census nobody reads, for a
    /// ledger built outside one.
    package init(
        account: UserId, accountKey: AccountKey, plaintext: any RelationPlaintextSource, authenticity: any MessageAuthenticitySource,
        homeserverClock: any HomeserverClock, vocabulary: ProjectionVocabulary, policy: CatchUpPolicy = .standard, profile: AccessProfile = .member,
        incomingCalls: any IncomingCallOffer = AnswerableCalls(), posting: PostingProfile = .standard, arrivals: ArrivalJournal = .notRecording(),
        census: ResourceCensus = .standalone()
    ) {
        self.arrivals = arrivals
        self.census = census
        self.account = account
        self.accountKey = accountKey
        self.plaintext = plaintext
        self.authenticity = authenticity
        self.homeserverClock = homeserverClock
        self.vocabulary = vocabulary
        self.policy = policy
        self.profile = profile
        self.incomingCalls = incomingCalls
        self.posting = posting
    }
}

/// The homeserver's clock as the ledger reads it (backbone 3.7): the runtime adapts its `ServerClockEstimate`.
package protocol HomeserverClock: Sendable {
    /// The homeserver's time now, unknown before any `Date` header was seen.
    var now: Knowledge<ServerInstant> { get }
}

/// A homeserver clock that never knows the time: rings end at the next owner's check and quarantine alerts
/// re-announce only after a withdrawal.
package struct UnknownHomeserverClock: HomeserverClock {
    /// The clock.
    package init() {}

    /// Always unknown.
    package var now: Knowledge<ServerInstant> {
        .unknown(.notYetLoaded)
    }
}

/// What one owner remembers between transactions and loses with its lease (PN 1.3.5): the arrival instant of each
/// live candidate still waiting for decryption or context, so a late key presents with its sound only while the
/// arrival is recent (PN 1.7.6), and of each live candidate shown as a placeholder, so a key that turns it into a
/// call invite after the grace rings for the lifetime left since the invite's receipt (PN 1.9 "Encrypted DM"); an
/// instant is forgotten when its candidate leaves those states, or with the lease. Candidates inherited from a previous owner have no instant, so neither a late key
/// nor a grace expiry presents them with a sound (CR-W7-12). It names the shown placeholders whose update waits for
/// the sender's device list (PN 1.7.6) until their context grace expires; a placeholder named here whose update was
/// posted or withdrawn meanwhile is passed over, so a transaction that rolls back never strands one, and a new owner
/// finds a previous owner's in the store (`NotificationLedger.adoptHeldUpdates`). It names the catch-up candidates
/// holding an individual grant for their sender's device list whose ranking gave them the episode's sound, so the
/// present sounds when it is posted; a previous owner's held grants are posted silently, as its other inherited
/// candidates are. It also carries the
/// sounding live present of the latest ledger pass from one pass to the next pass of the same transaction (the
/// ledger's, then the alert sources'), so the transaction's live presents share one sound (PN 1.7.4 step 9).
/// Last, it counts the candidate rows the per-room steps read, the counted work of a reduction (CR-W13-69), and the
/// evaluations and per-room views of catch-up rankings (`catchUpWork`), the counted work of a final segment.
package final class LedgerMemory: Sendable {
    /// Arrival instants by room and subject.
    private let arrivals = Mutex<[CandidateKey: ContinuousClock.Instant]>([:])
    /// The sounding live present the latest pass decided; every pass replaces it when it flushes its presents.
    private let liveSound = Mutex<LiveSoundRecord?>(nil)
    /// The open-candidate rows read so far by the per-room steps of this owner's passes.
    private let candidateReads = Mutex<Int64>(0)
    /// The catch-up rankings' evaluations and the most views one room held, over this owner's passes.
    private let rankingWork = Mutex(CatchUpWork(rankingEvaluations: 0, grantEvaluations: 0, peakRoomViews: 0))
    /// The shown placeholders whose update waits for the sender's device list.
    private let held = Mutex<Set<CandidateKey>>([])
    /// The held catch-up grants that took their episode's sound.
    private let soundingGrants = Mutex<Set<CandidateKey>>([])

    /// Empty memory.
    package init() {}

    /// Records the arrival of a live candidate.
    func arrived(_ key: CandidateKey, at instant: ContinuousClock.Instant) {
        arrivals.withLock { $0[key] = instant }
    }

    /// The arrival of a candidate this owner placed, if it still remembers it.
    func arrival(of key: CandidateKey) -> ContinuousClock.Instant? {
        arrivals.withLock { $0[key] }
    }

    /// Forgets a candidate that left the waiting states and its placeholder.
    func forget(_ key: CandidateKey) {
        _ = arrivals.withLock { $0.removeValue(forKey: key) }
        _ = soundingGrants.withLock { $0.remove(key) }
    }

    /// Records whether a catch-up candidate holding its individual grant for its sender's device list took the
    /// episode's sound; every hold decides it again, so a hold of a transaction that rolled back is overwritten.
    func holdGrant(_ key: CandidateKey, sounds: Bool) {
        soundingGrants.withLock { grants in
            if sounds {
                grants.insert(key)
            } else {
                grants.remove(key)
            }
        }
    }

    /// Whether a held catch-up grant this owner decided took its episode's sound.
    func grantSounds(_ key: CandidateKey) -> Bool {
        soundingGrants.withLock { $0.contains(key) }
    }

    /// Names a shown placeholder whose update waits for its sender's device list.
    func holdUpdate(_ key: CandidateKey) {
        _ = held.withLock { $0.insert(key) }
    }

    /// Forgets a held placeholder update once its context grace expired.
    func releaseUpdate(_ key: CandidateKey) {
        _ = held.withLock { $0.remove(key) }
    }

    /// The shown placeholders whose update waits for the sender's device list, in key order.
    var heldUpdates: [CandidateKey] {
        held.withLock { $0.sorted { ($0.room, $0.subject) < ($1.room, $1.subject) } }
    }

    /// Replaces the record of the latest pass's sounding live present (absent when the pass sounded none and found
    /// none of its transaction).
    func recordLiveSound(_ record: LiveSoundRecord?) {
        liveSound.withLock { $0 = record }
    }

    /// The open-candidate rows the per-room steps of this owner's passes have read (PN 1.7.4 steps 5 and 6: the
    /// reductions, the re-evaluations and the sender-label updates), summed over its transactions, a rolled-back one
    /// included. A segment that marks every room must read each open candidate of a marked room once, in its
    /// reductions; a room marked for nothing a re-evaluation needs reads none for re-evaluation (backbone 9.1;
    /// docs/TESTING.md rule 4), so tests compare this count with the open candidates of the marked rooms. It decides
    /// nothing.
    package var candidateRowsRead: Int64 {
        candidateReads.withLock { $0 }
    }

    /// Counts `rows` open-candidate rows a per-room step read.
    func read(candidates rows: Int) {
        candidateReads.withLock { $0 &+= Int64(truncatingIfNeeded: rows) }
    }

    /// The evaluations catch-up rankings of this owner's passes made, and the most candidate views one room of a final
    /// segment held at once, summed over its transactions, a rolled-back one included (backbone 9.1, BB-A22;
    /// docs/TESTING.md rule 4). A final segment evaluates each pending candidate once while it ranks, holding one
    /// room's views at a time, and evaluates again only the individual grants it presents; tests compare these counts
    /// with the candidates, the grants and the largest room instead of reading the footprint. It decides nothing.
    package var catchUpWork: CatchUpWork {
        rankingWork.withLock { $0 }
    }

    /// Counts one evaluation of a pending catch-up candidate, for ranking or for presenting a grant.
    func evaluated(for purpose: CatchUpEvaluation) {
        rankingWork.withLock { work in
            switch purpose {
            case .ranking: work.rankingEvaluations &+= 1
            case .grant: work.grantEvaluations &+= 1
            }
        }
    }

    /// Records that a final segment's ranking held `count` views of one room at once.
    func heldRoomViews(_ count: Int) {
        rankingWork.withLock { $0.peakRoomViews = max($0.peakRoomViews, count) }
    }

    /// The sounding live present recorded for `commit`, if the latest pass recorded one. The record is a claim the
    /// caller checks against its transaction's rows: a transaction that rolled back leaves a record whose row does
    /// not exist in the next transaction of the same commit number.
    func liveSound(in commit: Int64) -> LiveSoundRecord? {
        liveSound.withLock { record in record.flatMap { $0.commit == commit ? $0 : nil } }
    }
}

/// The counted work of catch-up rankings (`LedgerMemory.catchUpWork`).
package struct CatchUpWork: Sendable, Equatable {
    /// Evaluations of pending candidates made to rank them (a final segment's, a fetched placement's).
    package var rankingEvaluations: Int64
    /// Evaluations of granted candidates made to present their individual grants.
    package var grantEvaluations: Int64
    /// The most candidate views a final segment's ranking held for one room at once.
    package var peakRoomViews: Int

    /// Work from its parts.
    package init(rankingEvaluations: Int64, grantEvaluations: Int64, peakRoomViews: Int) {
        self.rankingEvaluations = rankingEvaluations
        self.grantEvaluations = grantEvaluations
        self.peakRoomViews = peakRoomViews
    }
}

/// Why a pending catch-up candidate is evaluated.
enum CatchUpEvaluation {
    /// To rank it.
    case ranking
    /// To present the individual grant its ranking gave it.
    case grant
}

/// The sounding live present of a ledger pass: the commit it belongs to, and the identifier and decision number of
/// its presented row, which only that present writes.
struct LiveSoundRecord: Sendable, Equatable {
    /// The commit being built when it was presented.
    let commit: Int64
    /// Its identifier.
    let identifier: NotificationIdentifier
    /// The `decision_seq` its present took.
    let decisionSeq: Int64
}

/// A candidate's key.
struct CandidateKey: Sendable, Hashable {
    /// The room.
    let room: RoomNid
    /// The subject.
    let subject: Int64
}
