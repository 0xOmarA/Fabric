package import FabricCore
package import FabricStore
package import FabricSync

/// What a reconciler works with: the owner's store, the presenter and the permission monitor of its process
/// (PN 1.3.5: built from the owner's `FencedWriter` when the lease is granted).
///
/// ```swift
/// let parts = ReconcilerParts(account: key, presenter: presenter, authorization: monitor, ledger: ledger, writer: writer,
///                             readers: readers, feed: feed, renderer: renderer, build: build, list: .shared, poster: .agent,
///                             health: model)
/// ```
package struct ReconcilerParts: Sendable {
    /// The account.
    package let account: AccountKey
    /// The presenter.
    package let presenter: any NotificationPresenter
    /// The process's permission monitor.
    package let authorization: AuthorizationMonitor
    /// The ledger registered with the writer, whose operations record dismissals and rejections.
    package let ledger: NotificationLedger
    /// The owner's writer.
    package let writer: FencedWriter
    /// The owner's readers.
    package let readers: ReaderPool
    /// The writer's change feed.
    package let feed: ChangeFeed
    /// Renders the typed text.
    package let renderer: NotificationTextRenderer
    /// The current account name for message subtitles, supplied when more than one account is signed in.
    package let accountForMessageSubtitle: @Sendable () async -> UserId?
    /// The running build, recorded with every add.
    package let build: BuildStamp
    /// Whether the delivered list survives a rebuild.
    package let list: DeliveredListMode
    /// The process the reconciler posts from, which every line of `NotificationLog` names.
    package let poster: ProcessRole
    /// Where a stall is reported.
    package let health: (any PosterHealthSink)?
    /// The assertion held for each pass, so the agent is not napped inside one (PN 1.2.4).
    package let activity: any ActivityAssertions
    /// Where a pass commits its record: the owner's writer, without a sync of the commit's own (a test puts a gate in
    /// front of it to hold a pass in its record).
    package let records: any PassRecordCommitting

    /// Parts from their values; `activity` holds nothing unless the role's composition root asks for assertions, and
    /// records are committed through `writer` unless `records` is given.
    package init(
        account: AccountKey, presenter: any NotificationPresenter, authorization: AuthorizationMonitor, ledger: NotificationLedger, writer: FencedWriter,
        readers: ReaderPool, feed: ChangeFeed, renderer: NotificationTextRenderer, build: BuildStamp, list: DeliveredListMode,
        poster: ProcessRole, health: (any PosterHealthSink)?, activity: any ActivityAssertions = NoActivityAssertions(), records: (any PassRecordCommitting)? = nil,
        accountForMessageSubtitle: @escaping @Sendable () async -> UserId? = { nil }
    ) {
        self.account = account
        self.presenter = presenter
        self.authorization = authorization
        self.ledger = ledger
        self.writer = writer
        self.readers = readers
        self.feed = feed
        self.renderer = renderer
        self.accountForMessageSubtitle = accountForMessageSubtitle
        self.build = build
        self.list = list
        self.poster = poster
        self.health = health
        self.activity = activity
        self.records = records ?? writer
    }
}

/// Where a reconciler pass commits its record (PN 1.8.3 step 6): one write transaction of the reconciler's job, whose
/// body returns the adds it recorded. The owner's `FencedWriter` is the one production committer, and it commits the
/// record without a sync of its own (`CommitFlush.deferred`).
package protocol PassRecordCommitting: Sendable {
    /// Runs `body` in one write transaction of `origin` stamped with `context`, and returns what it returned.
    func commitRecord(
        _ origin: CommitOrigin, context: CommitContext, _ body: @Sendable (inout WriteTransaction) throws(StoreFailure) -> Int
    ) async throws(StoreFailure) -> Int
}

/// The owner's writer commits a pass's record as one fenced write that makes no sync of its own (PN 1.8.3, 1.15;
/// BB-A23): the record holds the writer, which the sync's batches commit through, for its writes alone, never for an
/// `F_FULLFSYNC` that a loaded disk stretches (attack X2: p95 92 ms). A power cut before a later commit synced the log
/// loses the record whole, and the adds it recorded are found again from the delivered list without a second sounding
/// add (PN 1.8.4).
extension FencedWriter: PassRecordCommitting {
    /// One fenced write with a deferred flush.
    package func commitRecord(
        _ origin: CommitOrigin, context: CommitContext, _ body: @Sendable (inout WriteTransaction) throws(StoreFailure) -> Int
    ) throws(StoreFailure) -> Int {
        try write(origin, context: context, flush: .deferred, body).value
    }
}

/// Why the runtime woke the reconciler.
package enum ReconcileTrigger: Sendable, Equatable {
    /// The machine woke.
    case wake
    /// The interface role was activated.
    case activation
}

/// What one pass did, and when the next is due.
package struct PassOutcome: Sendable {
    /// The plan; absent when the delivered list could not be read, or the pass was cancelled before it planned, so no
    /// plan was made.
    package let plan: ReconcilerPlan?
    /// The requests the presenter accepted.
    package let added: [PresenterRequest]
    /// The adds recorded at the revision added (including first presents found already delivered).
    package let recorded: Int
    /// When the next pass is due.
    package let next: NextPass
}

/// When the next pass is due.
package enum NextPass: Sendable, Equatable {
    /// At once (the add limit left rows).
    case immediately
    /// At the next trigger, or the safety pass.
    case onSignal
    /// At the next trigger, or at this awake instant of the instance (a waiting row becomes stale).
    case at(Duration)
    /// After this delay (the presenter failed).
    case retry(after: Duration)
}

/// Whether the poster makes progress (`posterStalled`, PN 1.10.2).
package enum PosterProgress: Sendable, Equatable {
    /// Passes complete.
    case progressing
    /// Rows have been pending without a completed pass for five minutes of awake time.
    case stalled
}

/// Where the reconciler reports a stall: the process's health model.
package protocol PosterHealthSink: Sendable {
    /// `account`'s poster changed to `progress`.
    func posterProgressChanged(_ progress: PosterProgress, account: AccountKey) async
}

/// The store work of a reconciler instance: the snapshots its preparation and passes read with their SQLite steps,
/// and the record transactions its passes wrote (PN 1.8.3, 1.3.5). Tests compare it across the sizes of the delivered
/// list and the live rows (docs/TESTING.md rule 4): a pass reads the live rows' headers once and the planned adds'
/// payloads, records in one transaction, and preparation reads the pending rows alone. Nothing decides on it.
package struct ReconcilerWork: Sendable, Equatable {
    /// Snapshots read so far.
    package private(set) var snapshots = 0
    /// The SQLite steps of their statements.
    package private(set) var snapshotSteps: Int64 = 0
    /// Record transactions begun so far, one per pass that had something to record.
    package private(set) var recordCommits = 0

    /// Nothing done yet.
    init() {}

    /// Counts one snapshot that ran `steps` steps.
    mutating func read(_ steps: Int64) {
        snapshots += 1
        snapshotSteps &+= steps
    }

    /// Counts one record transaction.
    mutating func recordCommitted() {
        recordCommits += 1
    }
}

/// A snapshot's value with the SQLite steps its statements ran.
struct StepCounted<Value: Sendable>: Sendable {
    /// The value.
    let value: Value
    /// `ReadTransaction.statementSteps` when the value was read.
    let steps: Int64
}
