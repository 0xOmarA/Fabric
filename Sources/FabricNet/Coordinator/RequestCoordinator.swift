package import FabricAPI
package import FabricCore

/// The one sender of homeserver requests in a process (Law 13, ES 1.3).
///
/// Every request passes the same pipeline: admission (connectivity gate, stable-path hold for token
/// refreshes, per-operation 429 pauses, remote-server breakers, the negative cache, single flight and
/// concurrency slots), the transport with the token of the account's current credential generation,
/// deadlines by `TimeoutProfile`, classification into exactly one `NetworkFailure`, and the policy that
/// follows (decode, pause, credential recovery, coordinator retries for reads that ask for them). Network
/// epochs cancel every read that has received no response byte, whatever its profile, and never one that is
/// receiving bytes. The coordinator chooses no delay of its own: retries follow `RetryPolicy`.
///
/// ```swift
/// let coordinator = RequestCoordinator(configuration: CoordinatorConfiguration(
///     accounts: registry, credentials: credentialStore, transport: URLSessionTransport(appVersion: "1.0"),
///     time: .system, spill: .accounts(paths)))
/// let versions = try await coordinator.read(GetVersions(), scope: .account(key),
///     options: ReadOptions(base: SendOptions(trace: .random()), retry: .retryRead(.maintenance)))
/// ```
package actor RequestCoordinator {
    /// The configuration.
    let configuration: CoordinatorConfiguration
    /// The continuous clock, opened once; its races run as tracked children of the configuration's activity.
    let clock: OpenedClock
    /// Per-server breakers, also asked by EI before key batches.
    package nonisolated let breakers: RemoteServerBreakers
    /// Live byte counts for transfers and request traces.
    package nonisolated let progress: TransferProgressBoard
    /// Concurrency slots.
    let slots = RateClassGate()
    /// Exchanges in flight.
    let inFlight: InFlightTable
    /// Wakes admission waits: a tracked wait (backbone 3.7), raced against a gate's deadline by `OpenedClock.wait`.
    let signal = WakeSignal()
    /// Connectivity change subscribers.
    let connectivityUpdates = Broadcaster<ConnectivityChange>()
    /// Epoch advance subscribers.
    let epochUpdates = Broadcaster<EpochAdvance>()
    /// Per-operation pauses.
    var pauses = RateLimitGate()
    /// Remembered failures of keyed reads.
    var negativeCache: NegativeCache
    /// The app's own requests per scope, which the history fetch steps aside for (`untilForegroundQuiet(_:)`).
    let foreground = ForegroundRequests()
    /// Requests parked at an admission gate now (`net.admissionWaiters`, backbone 6.4).
    let admissionWaiters: LiveCounter
    /// Deadline watches running now, one per exchange being waited for (`net.deadlineWatches`, backbone 6.4).
    let deadlineWatches: LiveCounter
    /// The guest-token requests refused before any exchange because their operation is not on the guest list, by
    /// operation (`net.guestRefusals`, a run tally of the census, CR-W13-145): each is a defect of a guest profile (PN
    /// 1.3.7), which a test that records the tally sees by name.
    let guestRefusals: RunTally
    /// Reachability per homeserver.
    var connectivityModel = ConnectivityModel()
    /// The path and the epoch debounce.
    var debouncer = EpochDebouncer()
    /// The current epoch.
    var epoch = NetworkEpoch.initial
    /// The network observations `follow` has applied, reported through `networkFollowProgress`.
    var observationsApplied = 0
    /// When retry attempt counters last reset, so a flapping path resets them at most once per 60 s.
    var lastAttemptReset: ClockReading?
    /// The generation of attempt resets: retry loops restart their count when it moves.
    var attemptResetGeneration = 0

    /// A coordinator over `configuration`.
    package init(configuration: CoordinatorConfiguration) {
        self.configuration = configuration
        clock = OpenedClock.continuous(of: configuration.time).counted(in: configuration.census)
        inFlight = InFlightTable(census: configuration.census)
        negativeCache = NegativeCache(census: configuration.census)
        admissionWaiters = configuration.census.counter(CensusName("net.admissionWaiters"))
        deadlineWatches = configuration.census.counter(CensusName("net.deadlineWatches"))
        guestRefusals = configuration.census.tally(CensusName("net.guestRefusals"))
        breakers = RemoteServerBreakers(clock: clock)
        progress = TransferProgressBoard(clock: clock)
    }

    /// The current network epoch.
    package var currentEpoch: NetworkEpoch { epoch }

    /// The connectivity of `homeserver` now.
    package func connectivity(of homeserver: HomeserverURL) -> Connectivity {
        connectivityModel.connectivity(of: homeserver)
    }

    /// Connectivity changes from now on, one value per change; a tracked stream (backbone 3.7).
    package nonisolated func connectivityChanges() -> TrackedStream<ConnectivityChange> {
        connectivityUpdates.subscribe()
    }

    /// Epoch advances from now on; a tracked stream (backbone 3.7).
    package nonisolated func epochAdvances() -> TrackedStream<EpochAdvance> {
        epochUpdates.subscribe()
    }

    /// The source every caller of an exchange on the wire waits on (`ExternalWait`, backbone 3.7): a test host's `settle`
    /// lets the host settle while its requests wait at the server, and not while any other external wait runs.
    package static let exchangeWaitSource = Exchange.waitSource

    /// The number of exchanges on the wire, for tests and the idle budget (ES 1.3.9).
    package nonisolated var exchangesInFlight: Int {
        inFlight.all.count
    }

    /// Moves each time an exchange goes on or comes off the wire: read it before `exchangesInFlight`, then
    /// `exchangeChange(since:)` returns at the next move after that reading, never missing one in between.
    package nonisolated var exchangeChanges: Int {
        inFlight.changes.generation
    }

    /// Returns once an exchange went on or came off the wire after `exchangeChanges` read `generation`, or the calling
    /// task is cancelled: a test's settle waits here for an answer on its way back instead of asking again in a loop.
    package nonisolated func exchangeChange(since generation: Int) async {
        await inFlight.changes.wait(since: generation)
    }

    /// The callers attached to exchanges on the wire, the starters and their single-flight joiners, so a
    /// test can tell when identical reads have all joined one exchange before it answers it.
    package nonisolated var callersInFlight: Int {
        inFlight.all.map(\.attachedCallers).reduce(0, +)
    }

    /// Changes to requests waiting for a concurrency slot. Read the generation before taking a queue count
    /// so its next change cannot be missed.
    package nonisolated var slotQueueChanges: WakeSignal { slots.queueChanges }

    /// Requests waiting to take a concurrency slot in this scope and class.
    package nonisolated func queuedRequests(in scope: RequestScope, rateClass: RateClass) -> Int {
        slots.queued(SlotKey(scope: scope, rateClass: rateClass))
    }
}
