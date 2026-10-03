internal import Synchronization

/// Delivery of commit records to in-process subscribers, from the writer or the watcher (backbone 2.5).
///
/// Publishing never blocks and never waits for a subscriber: each subscriber has a mailbox that collects
/// records and one buffered wakeup, so a burst of 300 commits during catch-up becomes one drain and one UI
/// application per frame (Law 21). There is no persisted change log.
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

    /// An empty feed.
    package init() {}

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

    /// Adds a mailbox and returns its subscription.
    private func register(_ mailbox: Mailbox) -> ChangeSubscription {
        let number = mailboxes.withLock { state in
            state.next += 1
            state.byNumber[state.next] = mailbox
            return state.next
        }
        return ChangeSubscription(feed: self, number: number, mailbox: mailbox)
    }

    /// Removes a subscription's mailbox.
    fileprivate func unsubscribe(_ number: Int) {
        _ = mailboxes.withLock { $0.byNumber.removeValue(forKey: number) }
    }
}

/// One subscriber's coalescing mailbox (backbone 2.5).
package final class ChangeSubscription: Sendable {
    /// At most one buffered wakeup.
    package let wakeups: AsyncStream<Void>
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
}

/// Pending records and the wakeup stream of one subscription.
private final class Mailbox: Sendable {
    /// What the subscriber cares about.
    private let interest: MailboxInterest
    /// Records not drained yet.
    private let pending = Mutex<[CommitRecord]>([])
    /// The wakeup stream handed to the subscriber.
    let wakeups: AsyncStream<Void>
    /// Its continuation, buffering at most one wakeup.
    private let continuation: AsyncStream<Void>.Continuation

    /// An empty mailbox.
    init(interest: MailboxInterest) {
        self.interest = interest
        (wakeups, continuation) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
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
