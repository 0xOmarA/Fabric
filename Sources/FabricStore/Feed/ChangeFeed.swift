package import FabricCore
internal import Synchronization

/// Delivery of commit records to in-process subscribers, from the writer or the watcher (backbone 2.5).
///
/// Publishing never blocks and never waits for a subscriber: each subscriber has a mailbox that collects
/// records and one buffered wakeup, so a burst of 300 commits during catch-up becomes one drain and one UI
/// application per frame (Law 21). There is no persisted change log.
///
/// A subscriber waiting for its wakeup is at a tracked wait (`TrackedStream`, backbone 3.7): a loop parked on it is
/// idle, and a publish counts it busy again before it runs, so a manual clock's `settle()` after a commit returns once
/// every subscriber has handled it.
///
/// ```swift
/// let subscription = feed.subscribe([.summary, .unreadCounts])
/// for await _ in subscription.wakeups {
///     let records = subscription.drain()
///     // re-query the dirty scopes once for all of them
/// }
/// ```
package final class ChangeFeed: Sendable {
    /// Live mailboxes by subscription number.
    private let mailboxes = Mutex<FeedMailboxes>(FeedMailboxes())
    /// Live subscriptions in the composition's census (`feed.subscribers`, backbone 6.4): a listener a view model or a
    /// loop forgets to cancel shows as one more per room opened or per restart.
    private let subscribers: LiveCounter
    /// The census of the composition that built this feed (backbone 6.4): what is built over the feed (a relay's
    /// watched feed, a view model's task root, a send's decryption) counts there too, so a model that only receives the
    /// feed still counts in its composition's census.
    package let census: ResourceCensus

    /// An empty feed whose subscriptions count in `census`.
    package init(census: ResourceCensus = .standalone()) {
        self.census = census
        subscribers = census.counter(CensusName("feed.subscribers"))
    }

    /// Publishes one record to every subscriber interested in a kind it changed.
    package func publish(_ record: CommitRecord) {
        let interested = mailboxes.withLock { $0.byNumber.values.filter { $0.wants(record) } }
        interested.forEach { $0.deliver(record) }
        mailboxes.withLock { state in
            if let latest = state.latest, latest >= record.version { return }
            state.latest = record.version
        }
    }

    /// The newest version delivered, including records received directly from a local writer.
    package var latestPublished: StoreVersion? {
        mailboxes.withLock { $0.latest }
    }

    /// While this process owns the store, deliver to the window's feed in the same turn as the
    /// writer's subscribers. In particular its snapshot latches must be set before the write returns.
    package func forwarding(
        to window: ChangeFeed, isolation: isolated (any Actor)? = #isolation, _ body: () async -> Void
    ) async {
        guard window !== self else { return await body() }
        let number = register(window)
        defer { unsubscribe(number) }
        await body()
    }

    /// Registers a subscriber; it owns the returned subscription and cancels it in deinit.
    package func subscribe(_ interest: Set<InputKind>) -> ChangeSubscription {
        subscription(over: Mailbox(interest: .kinds(interest)))
    }

    /// Registers a subscriber to every commit, including commits that changed no input (bookkeeping only),
    /// for consumers that care that the store moved rather than what changed (`CommitSignalPoster`).
    package func subscribeToEveryCommit() -> ChangeSubscription {
        subscription(over: Mailbox(interest: .everyCommit))
    }

    /// Registers a latch over the commits published from now on (CR-W13-138): it keeps one fact, whether `sets` accepted
    /// one of them, and never a record, so a watch held across any number of commits before anyone looks keeps a constant
    /// amount (a send's share wait, DC 12.4). A subscription its holder does not drain keeps every record it wants until
    /// it is drained. `sets` runs on the publishing task outside the feed's lock, until the latch is set; a set latch
    /// stays set. Its owner leaves the feed in deinit or earlier with `cancel()`, and it counts in `feed.subscribers`
    /// meanwhile, as a subscription does.
    package func latch(setBy sets: @escaping @Sendable (CommitRecord) -> Bool) -> CommitLatch {
        let box = LatchBox(sets: sets)
        return CommitLatch(feed: self, number: register(box), box: box)
    }

    /// The number of live subscriptions (tests and diagnostics).
    package var subscriberCount: Int {
        mailboxes.withLock { $0.byNumber.count }
    }

    /// The records the live subscriptions hold undrained, summed (tests and diagnostics, CR-W13-138): a subscription whose
    /// holder does not drain it keeps one more per commit it wants, a latch none, so a test counts what a held watch
    /// keeps after N commits instead of reading memory.
    package var heldRecordCount: Int {
        let sinks = mailboxes.withLock { Array($0.byNumber.values) }
        return sinks.reduce(0) { $0 + $1.heldRecords }
    }

    /// Returns `.reached` once at least `count` subscriptions are live (at once when they already are), resumed by the
    /// registration that makes the count, or `.cancelled` when the calling task is cancelled first.
    ///
    /// A test publishes only after the code under test subscribed, so no record is published into a feed nobody
    /// listens to yet; code that never subscribes leaves the test parked for the runner's no-progress watchdog
    /// instead of reading a count early. The wait is a tracked wait (backbone 3.7).
    package func subscribed(atLeast count: Int) async -> ActivityWaitEnd {
        let ticket = mailboxes.withLock { state -> Int in
            state.nextWaiter += 1
            return state.nextWaiter
        }
        return await withTaskCancellationHandler {
            await TrackedContinuation.wait { (resumer: TrackedResumer<ActivityWaitEnd, Never>) in
                let now = mailboxes.withLock { state -> ActivityWaitEnd? in
                    if state.byNumber.count >= count {
                        return .reached
                    }
                    if Task.isCancelled {
                        return .cancelled
                    }
                    state.countWaiters[ticket] = SubscriberCountWaiter(count: count, resumer: resumer)
                    return nil
                }
                if let now {
                    resumer.resume(returning: now)
                }
            }
        } onCancel: {
            let waiter = mailboxes.withLock { $0.countWaiters.removeValue(forKey: ticket) }
            waiter?.resumer.resume(returning: .cancelled)
        }
    }

    /// Registers `mailbox` and returns its subscription.
    private func subscription(over mailbox: Mailbox) -> ChangeSubscription {
        ChangeSubscription(feed: self, number: register(mailbox), mailbox: mailbox)
    }

    /// Adds a sink and returns its number; wakes the count waiters the new count satisfies.
    private func register(_ sink: any FeedSink) -> Int {
        let (number, satisfied) = mailboxes.withLock { state in
            state.next += 1
            state.byNumber[state.next] = sink
            subscribers.opened()
            return (state.next, state.takeSatisfiedWaiters())
        }
        satisfied.forEach { $0.resume(returning: .reached) }
        return number
    }

    /// Removes a subscription's mailbox or a latch; a second call for the same number does nothing.
    fileprivate func unsubscribe(_ number: Int) {
        mailboxes.withLock { state in
            if state.byNumber.removeValue(forKey: number) != nil {
                subscribers.closed()
            }
        }
    }
}

/// A window feed can receive the writer's records directly. It retains no queue of its own.
extension ChangeFeed: FeedSink {
    fileprivate func wants(_ record: CommitRecord) -> Bool { true }
    fileprivate func deliver(_ record: CommitRecord) { publish(record) }
    fileprivate var heldRecords: Int { 0 }
}

/// One subscriber's coalescing mailbox (backbone 2.5).
package final class ChangeSubscription: Sendable {
    /// At most one buffered wakeup; waiting for one is a tracked wait (backbone 3.7).
    package let wakeups: TrackedStream<Void>
    /// The feed it is registered with.
    private let feed: ChangeFeed
    /// Its number in the feed.
    private let number: Int
    /// Its pending records.
    private let mailbox: Mailbox

    /// A subscription over a registered mailbox.
    fileprivate init(feed: ChangeFeed, number: Int, mailbox: Mailbox) {
        self.feed = feed
        self.number = number
        self.mailbox = mailbox
        wakeups = mailbox.wakeups
    }

    /// Takes every pending record.
    package func drain() -> [CommitRecord] {
        mailbox.drain()
    }

    /// A commit may already be queued before the task that handles its wakeup runs.
    package var hasPendingRecords: Bool { mailbox.heldRecords != 0 }

    /// While a view is hidden, remember just the first commit that invalidates it without
    /// waking a listener. Pass nil before draining on return to resume ordinary delivery.
    /// The predicate runs under this mailbox's lock and must only inspect the record.
    package func coalesce(whileHidden matches: (@Sendable (CommitRecord) -> Bool)?) {
        mailbox.coalesce(whileHidden: matches)
    }

    /// Leaves the feed now and ends the wakeups, as its release does: a holder whose watch must end while a wait still
    /// holds the subscription (a picker closed while its loop waits for the next commit) calls this, and the wait ends.
    package func cancel() {
        feed.unsubscribe(number)
        mailbox.finish()
    }

    /// Leaves the feed and ends the wakeup stream.
    deinit {
        cancel()
    }
}

/// A subscriber that only keeps whether a commit it waits for came (`ChangeFeed.latch(setBy:)`, CR-W13-138): a send's
/// share wait holds one from its step's transaction until the wait ends, across any number of commits nobody drains.
///
/// ```swift
/// let latch = feed.latch { record in record.commitSeq > since }
/// for await _ in latch.wakeups where latch.isSet { break }
/// ```
package final class CommitLatch: Sendable {
    /// One wakeup once it is set; waiting for it is a tracked wait (backbone 3.7). The stream ends when the latch leaves
    /// the feed, so a wait on a cancelled latch ends too.
    package let wakeups: TrackedStream<Void>
    /// The feed it is registered with.
    private let feed: ChangeFeed
    /// Its number in the feed.
    private let number: Int
    /// Its state.
    private let box: LatchBox

    /// A latch over a registered box.
    fileprivate init(feed: ChangeFeed, number: Int, box: LatchBox) {
        self.feed = feed
        self.number = number
        self.box = box
        wakeups = box.wakeups
    }

    /// Whether a record its test accepted was published since it was registered.
    package var isSet: Bool {
        box.isSet
    }

    /// Leaves the feed now and ends the wakeups, as its release does: a holder that must stop watching while a wait still
    /// holds the latch calls this, and the wait ends.
    package func cancel() {
        feed.unsubscribe(number)
        box.finish()
    }

    /// Leaves the feed.
    deinit {
        cancel()
    }
}

/// One recipient of a commit record.
private protocol FeedSink: AnyObject, Sendable {
    /// Whether it wants the record.
    func wants(_ record: CommitRecord) -> Bool
    /// Takes the record, outside the feed's lock.
    func deliver(_ record: CommitRecord)
    /// The records it holds undrained (`ChangeFeed.heldRecordCount`).
    var heldRecords: Int { get }
}

/// The feed's registry of mailboxes and latches.
private struct FeedMailboxes: Sendable {
    /// High-water mark of completed deliveries.
    var latest: StoreVersion?
    /// The last number handed out.
    var next = 0
    /// Live mailboxes and latches.
    var byNumber: [Int: any FeedSink] = [:]
    /// Tasks waiting in `subscribed(atLeast:)`, by ticket.
    var countWaiters: [Int: SubscriberCountWaiter] = [:]
    /// The last waiter ticket handed out.
    var nextWaiter = 0

    /// Removes and returns the resumers of the waiters the live count satisfies.
    mutating func takeSatisfiedWaiters() -> [TrackedResumer<ActivityWaitEnd, Never>] {
        let live = byNumber.count
        let tickets = countWaiters.filter { $0.value.count <= live }.keys
        return tickets.compactMap { countWaiters.removeValue(forKey: $0)?.resumer }
    }
}

/// One task waiting for a number of live subscriptions.
private struct SubscriberCountWaiter: Sendable {
    /// The number it waits for.
    let count: Int
    /// Its wait.
    let resumer: TrackedResumer<ActivityWaitEnd, Never>
}

/// Pending records and the wakeup stream of one subscription.
private final class Mailbox: FeedSink {
    /// What the subscriber cares about.
    private let interest: MailboxInterest
    /// Records not drained yet.
    private let pending = Mutex(Pending())

    private struct Pending: Sendable {
        var records: [CommitRecord] = []
        var invalidates: (@Sendable (CommitRecord) -> Bool)?
    }
    /// The wakeup stream handed to the subscriber.
    let wakeups: TrackedStream<Void>
    /// Its continuation, buffering at most one wakeup.
    private let continuation: TrackedStream<Void>.Continuation

    /// An empty mailbox.
    init(interest: MailboxInterest) {
        self.interest = interest
        let pair = TrackedStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        wakeups = pair.stream
        continuation = pair.continuation
    }

    /// Whether the subscriber wants the record.
    func wants(_ record: CommitRecord) -> Bool {
        switch interest {
        case .kinds(let kinds): !kinds.isDisjoint(with: record.changes.kinds)
        case .everyCommit: true
        }
    }

    /// Use the same mailbox across transitions. A publisher that already selected this
    /// mailbox before the view opened or closed must still deliver to the new state.
    func deliver(_ record: CommitRecord) {
        let wake = pending.withLock { state in
            if let invalidates = state.invalidates {
                if state.records.isEmpty, invalidates(record) { state.records.append(record) }
                return false
            }
            state.records.append(record)
            return true
        }
        if wake { continuation.yield(()) }
    }

    /// Include records that arrived before the listener could drain the previous wakeup.
    func coalesce(whileHidden matches: (@Sendable (CommitRecord) -> Bool)?) {
        pending.withLock { state in
            state.invalidates = matches
            if let matches {
                state.records = state.records.first(where: matches).map { [$0] } ?? []
            }
        }
    }

    /// Takes every pending record.
    func drain() -> [CommitRecord] {
        pending.withLock { state in
            defer { state.records.removeAll() }
            return state.records
        }
    }

    /// The records not drained yet.
    var heldRecords: Int {
        pending.withLock { $0.records.count }
    }

    /// Ends the wakeup stream.
    func finish() {
        continuation.finish()
    }
}

/// The one fact a latch keeps, and its wakeup stream.
private final class LatchBox: FeedSink {
    /// Which records set it.
    private let sets: @Sendable (CommitRecord) -> Bool
    /// Whether one did.
    private let state = Mutex(LatchState.open)
    /// The wakeup stream handed to the holder.
    let wakeups: TrackedStream<Void>
    /// Its continuation, buffering at most one wakeup.
    private let continuation: TrackedStream<Void>.Continuation

    /// An open latch set by the first record `sets` accepts.
    init(sets: @escaping @Sendable (CommitRecord) -> Bool) {
        self.sets = sets
        let pair = TrackedStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        wakeups = pair.stream
        continuation = pair.continuation
    }

    /// Every record: `deliver` tests it outside the feed's lock.
    func wants(_ record: CommitRecord) -> Bool {
        true
    }

    /// Sets the latch and wakes the holder once, when the record is the first `sets` accepts.
    func deliver(_ record: CommitRecord) {
        guard !isSet, sets(record) else {
            return
        }
        let opened = state.withLock { state -> Bool in
            defer { state = .set }
            return state == .open
        }
        if opened {
            continuation.yield(())
        }
    }

    /// None: a latch keeps no record.
    var heldRecords: Int {
        0
    }

    /// Whether a record set it.
    var isSet: Bool {
        state.withLock { $0 == .set }
    }

    /// Ends the wakeup stream.
    func finish() {
        continuation.finish()
    }
}

/// Whether a latch was set.
private enum LatchState: Sendable {
    /// No accepted record yet.
    case open
    /// A record its test accepted came.
    case set
}

/// What a mailbox collects.
private enum MailboxInterest: Sendable {
    /// Records that changed at least one of these kinds.
    case kinds(Set<InputKind>)
    /// Every record.
    case everyCommit
}
