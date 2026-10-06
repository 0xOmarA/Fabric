internal import FabricCore
internal import FabricStore

/// The catch-up episode of one sync position as a transaction uses it (PN 1.7.5): opened by the first segment of
/// a response whose window is not continuous within 120 s, keyed by the request's `SyncPositionDigest`, so a
/// re-request from the same position after a yield, kill or crash continues its budget and sound, and a later
/// continuity loss (another epoch, another digest) opens a fresh one.
struct EpisodeContext {
    /// The episode.
    let id: Int64
    /// Whether the final segment committed.
    var response: EpisodeResponse
    /// Individual grants so far.
    var individualUsed: Int64
    /// Whether the one catch-up sound is spent.
    var sound: EpisodeSound
    /// Whether this transaction changed it.
    private var changed = false

    /// The episode of a sync segment that opens or continues one; `nil` for every other transaction.
    static func open(for origin: LedgerOrigin, in txn: inout WriteTransaction) throws(StoreFailure) -> EpisodeContext? {
        guard case .stream(let window, _, let position, _) = origin, ArrivalClassifier.opensEpisode(window, liveBound: ArrivalClassifier.liveBound) else {
            return nil
        }
        if let row = try txn.query(EpisodeQuery.byDigest, position.bytes).first {
            return EpisodeContext(id: row.id, response: row.response, individualUsed: row.individualUsed, sound: row.sound)
        }
        try txn.execute(EpisodeWrite.insert, position.bytes, effect: .changes([.notificationLedger: [.account]]))
        guard let row = try txn.query(EpisodeQuery.byDigest, position.bytes).first else {
            throw .constraint(ConstraintName(kind: .storeInvariant, detail: "notify_episode missing after insert"))
        }
        return EpisodeContext(id: row.id, response: row.response, individualUsed: row.individualUsed, sound: row.sound)
    }

    /// An episode from its stored values.
    init(id: Int64, response: EpisodeResponse, individualUsed: Int64, sound: EpisodeSound) {
        self.id = id
        self.response = response
        self.individualUsed = individualUsed
        self.sound = sound
    }

    /// An episode from its row.
    init(row: EpisodeRow) {
        self.init(id: row.id, response: row.response, individualUsed: row.individualUsed, sound: row.sound)
    }

    /// Records that a present of the episode's response sounded.
    mutating func spendSound() {
        guard sound == .unused else {
            return
        }
        sound = .used
        changed = true
    }

    /// Records a ranking's budget.
    mutating func record(_ budget: EpisodeBudget) {
        individualUsed = Int64(budget.used)
        if budget.sound == .used {
            sound = .used
        }
        changed = true
    }

    /// Marks the response applied.
    mutating func applied() {
        response = .applied
        changed = true
    }

    /// Stores the episode when it changed, and deletes it once it is applied with no gap work.
    func store(in txn: inout WriteTransaction) throws(StoreFailure) {
        if changed {
            try txn.execute(
                EpisodeUpdate.progress, Parameters(response, individualUsed, sound, id), effect: .changes([.notificationLedger: [.account]]))
        }
        try txn.execute(EpisodeDelete.ifEnded, id, effect: .changes([.notificationLedger: [.account]]))
    }
}
