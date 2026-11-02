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
    }

    /// Registers a subscriber; it owns the returned subscription and cancels it in deinit.
    package func subscribe(_ interest: Set<InputKind>) -> ChangeSubscription {
        register(Mailbox(interest: .kinds(interest)))
    }

    /// Registers a subscriber to every commit, including commits that changed no input (bookkeeping only),
    /// for consumers that care that the store moved rather than what changed (`CommitSignalPoster`).
    package func subscribeToEveryCommit() -> ChangeSubscription {
        register(Mailbox(interest: .everyCommit))
    }

    /// The number of live subscriptions (tests and diagnostics).
    package var subscriberCount: Int {
        mailboxes.withLock { $0.byNumber.count }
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

    /// Adds a mailbox and returns its subscription; wakes the count waiters the new count satisfies.
    private func register(_ mailbox: Mailbox) -> ChangeSubscription {
        let (number, satisfied) = mailboxes.withLock { state in
            state.next += 1
            state.byNumber[state.next] = mailbox
            subscribers.opened()
            return (state.next, state.takeSatisfiedWaiters())
        }
        satisfied.forEach { $0.resume(returning: .reached) }
        return ChangeSubscription(feed: self, number: number, mailbox: mailbox)
    }

    /// Removes a subscription's mailbox.
    fileprivate func unsubscribe(_ number: Int) {
        mailboxes.withLock { state in
            if state.byNumber.removeValue(forKey: number) != nil {
                subscribers.closed()
            }
        }
    }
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

    /// Leaves the feed and ends the wakeup stream.
    deinit {
        feed.unsubscribe(number)
        mailbox.finish()
    }
}

/// The feed's registry of mailboxes.
private struct FeedMailboxes: Sendable {
    /// The last number handed out.
    var next = 0
    /// Live mailboxes.
    var byNumber: [Int: Mailbox] = [:]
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
private final class Mailbox: Sendable {
    /// What the subscriber cares about.
    private let interest: MailboxInterest
    /// Records not drained yet.
    private let pending = Mutex<[CommitRecord]>([])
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

    /// Stores the record and wakes the subscriber.
    func deliver(_ record: CommitRecord) {
        pending.withLock { $0.append(record) }
        continuation.yield(())
    }

    /// Takes every pending record.
    func drain() -> [CommitRecord] {
        pending.withLock { records in
            defer { records.removeAll() }
            return records
        }
    }

    /// Ends the wakeup stream.
    func finish() {
        continuation.finish()
    }
}

/// What a mailbox collects.
private enum MailboxInterest: Sendable {
    /// Records that changed at least one of these kinds.
    case kinds(Set<InputKind>)
    /// Every record.
    case everyCommit
}
