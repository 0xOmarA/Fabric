package import FabricCore
package import FabricStore
package import FabricSync

/// What a reconciler works with: the owner's store, the presenter and the permission monitor of its process
/// (PN 1.3.5: built from the owner's `FencedWriter` when the lease is granted).
///
/// ```swift
/// let parts = ReconcilerParts(account: key, presenter: presenter, authorization: monitor, ledger: ledger, writer: writer,
///                             readers: readers, feed: feed, renderer: renderer, build: build, list: .shared, health: model)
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
    /// The running build, recorded with every add.
    package let build: BuildStamp
    /// Whether the delivered list survives a rebuild.
    package let list: DeliveredListMode
    /// Where a stall is reported.
    package let health: (any PosterHealthSink)?
    /// The assertion held for each pass, so the agent is not napped inside one (PN 1.2.4).
    package let activity: any ActivityAssertions

    /// Parts from their values; `activity` holds nothing unless the role's composition root asks for assertions.
    package init(
        account: AccountKey, presenter: any NotificationPresenter, authorization: AuthorizationMonitor, ledger: NotificationLedger, writer: FencedWriter,
        readers: ReaderPool, feed: ChangeFeed, renderer: NotificationTextRenderer, build: BuildStamp, list: DeliveredListMode,
        health: (any PosterHealthSink)?, activity: any ActivityAssertions = NoActivityAssertions()
    ) {
        self.account = account
        self.presenter = presenter
        self.authorization = authorization
        self.ledger = ledger
        self.writer = writer
        self.readers = readers
        self.feed = feed
        self.renderer = renderer
        self.build = build
        self.list = list
        self.health = health
        self.activity = activity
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
