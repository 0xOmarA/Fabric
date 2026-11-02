package import FabricAccount
package import FabricCore
package import FabricRuntime
package import FabricStore
internal import Synchronization
internal import os

/// Keeps one account's UI change feed moving whoever owns the store (backbone 2.5, 3.4; ES 1.8.3).
///
/// The window's view models subscribe to one feed per account for the life of the window, while ownership comes and
/// goes underneath: the first frame is drawn before this process owns anything, the agent may own for seconds after
/// the app starts, and a handover replaces the owner's writer and its feed. So the relay follows the account's
/// ownership state:
///
/// | This process | The UI feed gets |
/// |--------------|------------------|
/// | owns the account | every record of the owner's writer feed, republished as it is (precise scopes) |
/// | does not own it | the coarse records of a `CrossProcessCommitWatcher` over the UI's reader pool (every kind at account scope, on each `storeCommitted` signal, on a poke, and every 5 minutes) |
///
/// The relay keeps the store version the UI feed last carried (`FeedPosition`): the version the window read when the
/// surface opened, then every record it republished or published itself. At each switch it reads the store once and
/// publishes one coarse record when the store moved past that position, and the watcher starts from the same
/// position; the watcher's `storeCommitted` subscription is taken before that read. So a commit that lands between
/// the two sources, before the read or after it, is never lost: one counted as published was published, and one after
/// the read either moves the version the watcher compares or wakes it through the subscription. A lost wakeup costs
/// latency, never correctness.
///
/// ```swift
/// let relay = AccountFeedRelay(account: key, ownership: runtime.coordinator, readers: pool, feed: uiFeed, signals: signals,
///                              sealing: sealing, time: time, position: .seen(openedAt))
/// group.addTask { await relay.run() }
/// ```
package actor AccountFeedRelay {
    /// The account.
    private let account: AccountKey
    /// The process's ownership, for the owner's feed.
    private let ownership: any OwnerFeedSource
    /// The UI's reader pool.
    private let readers: ReaderPool
    /// The UI feed the models subscribe to.
    private let feed: ChangeFeed
    /// The cross-process wakeups.
    private let signals: any ProcessSignals
    /// The store's sealing key, whose late arrival refreshes the window.
    private let sealing: AccountSealingKey
    /// The clocks of the watcher's safety net and the activity its loops are counted in.
    private let time: TimeSource
    /// The store version the UI feed carried last.
    package private(set) var position: FeedPosition
    /// Records republished from owners (tests and diagnostics).
    package private(set) var relayed = 0
    /// Coarse records published at switches (tests and diagnostics).
    package private(set) var catchUps = 0
    /// Cross-process watchers started (tests and diagnostics).
    package private(set) var watchersStarted = 0
    /// Notified each time a cross-process watcher starts, after `watchersStarted` counted it: a test waits on it
    /// (`watcherStarts.wait(since: 0)`) instead of polling the count.
    package nonisolated let watcherStarts = WakeSignal()

    /// A relay of `account` into `feed`, whose models have read the store at `position`.
    package init(
        account: AccountKey, ownership: any OwnerFeedSource, readers: ReaderPool, feed: ChangeFeed, signals: any ProcessSignals,
        sealing: AccountSealingKey, time: TimeSource, position: FeedPosition
    ) {
        self.account = account
        self.ownership = ownership
        self.readers = readers
        self.feed = feed
        self.signals = signals
        self.sealing = sealing
        self.time = time
        self.position = position
    }

    /// Follows the account's ownership and its sealing key until the calling task is cancelled.
    package func run() async {
        let keys = sealing.availabilityChanges()
        await withTrackedTaskGroup(in: time.activity, of: Void.self) { group in
            group.addTask("feedRelay.ownership") { await self.followOwnership() }
            group.addTask("feedRelay.sealingKey") {
                for await change in keys {
                    if case .available = change {
                        await self.refreshAll()
                    }
                }
            }
            await group.waitForAll()
        }
    }

    /// Follows the account's ownership until the calling task is cancelled.
    private func followOwnership() async {
        while !Task.isCancelled {
            /* A fresh subscription each round, taken before the ownership is read, so no change between the read and
               the wait is missed; a stream whose consumer was cancelled has ended and cannot be read again. */
            let changes = ownership.stateChanges()
            switch await ownership.ownerFeed(of: account) {
            case .owning(let owner): await relayOwner(owner, until: changes)
            case .notOwning: await watch(until: changes)
            }
        }
    }

    /// Republishes the owner's records until this process stops owning.
    private func relayOwner(_ owner: OwnerFeed, until changes: TrackedStream<OwnershipChange>) async {
        let subscription = owner.feed.subscribeToEveryCommit()
        await catchUp()
        let account = account
        let generation = owner.generation
        await withTrackedTaskGroup(in: time.activity, of: Void.self) { group in
            group.addTask("feedRelay.owner") {
                for await _ in subscription.wakeups {
                    await self.republish(subscription.drain())
                }
            }
            group.addTask("feedRelay.ownerChanges") {
                for await change in changes where change.account == account {
                    if case .owning(let current) = change.state, current == generation {
                        continue
                    }
                    return
                }
            }
            await group.next()
            group.cancelAll()
        }
    }

    /// Runs the cross-process watcher until this process owns the account.
    ///
    /// The watcher's signal subscription is taken first, then the store is read for the catch-up, and the watcher
    /// starts from the position the feed then carries, so a commit made by the new owner at any point of the switch
    /// is published.
    private func watch(until changes: TrackedStream<OwnershipChange>) async {
        let wakeups = PresubscribedSignals(signals)
        await catchUp()
        guard case .seen(let baseline) = position else {
            await waitForOwnership(changes)
            return
        }
        let watched = ChangeFeed(census: feed.census)
        let subscription = watched.subscribeToEveryCommit()
        let watcher = CrossProcessCommitWatcher(readers: readers, feed: watched, signals: wakeups, account: account, time: time, baseline: baseline)
        watchersStarted += 1
        watcherStarts.notify()
        await withTrackedTaskGroup(in: time.activity, of: Void.self) { group in
            group.addTask("feedRelay.watcher") { await watcher.run() }
            group.addTask("feedRelay.watched") {
                for await _ in subscription.wakeups {
                    await self.republish(subscription.drain())
                }
            }
            group.addTask("feedRelay.untilOwned") { await self.waitForOwnership(changes) }
            await group.next()
            group.cancelAll()
        }
    }

    /// Returns when this process owns the account.
    private func waitForOwnership(_ changes: TrackedStream<OwnershipChange>) async {
        if case .owning = await ownership.ownerFeed(of: account) {
            return
        }
        for await change in changes where change.account == account {
            if case .owning = change.state {
                return
            }
        }
    }

    /// Publishes one coarse record when the store moved past the feed's position.
    private func catchUp() async {
        guard let now = await currentVersion() else {
            return
        }
        if case .seen(let seen) = position, seen == now {
            return
        }
        publishCoarse(at: now)
    }

    /// Publishes one coarse record at the store's current version, so every model reads again.
    private func refreshAll() async {
        guard let now = await currentVersion() else {
            return
        }
        publishCoarse(at: now)
    }

    /// Publishes a coarse record of `version` and moves the position to it.
    private func publishCoarse(at version: StoreVersion) {
        feed.publish(CommitRecord(commitSeq: version.commitSeq, generation: version.generation, origin: .otherProcess, changes: .everything))
        advance(to: version)
        catchUps += 1
    }

    /// Republishes `records` (an owner's, or the watcher's) to the UI feed and moves the position past them.
    private func republish(_ records: [CommitRecord]) {
        for record in records {
            feed.publish(record)
            advance(to: record.version)
        }
        relayed += records.count
    }

    /// Moves the position to `version` unless it already carries a later one.
    private func advance(to version: StoreVersion) {
        if case .seen(let seen) = position, version <= seen {
            return
        }
        position = .seen(version)
    }

    /// The store's version as the UI's readers see it now, absent when the store cannot be read.
    private func currentVersion() async -> StoreVersion? {
        do {
            return try await readers.read { _ in () }.version
        } catch {
            Log.ui.error("the account store could not be read for its version: \(String(describing: error), privacy: .public)")
            return nil
        }
    }
}

/// The store version an account's UI feed carried last: what its models have been told about.
nonisolated package enum FeedPosition: Sendable, Equatable {
    /// The models read the store at this version, or the feed carried a record of it.
    case seen(StoreVersion)
    /// The store could not be read when the surface opened, and no record has been carried since.
    case unread

    /// The version `readers` show now, or `unread` when the store cannot be read.
    package static func current(of readers: ReaderPool) async -> FeedPosition {
        do {
            return .seen(try await readers.read { _ in () }.version)
        } catch {
            Log.ui.error("the account store could not be read for its version: \(String(describing: error), privacy: .public)")
            return .unread
        }
    }
}

/// What the relay reads of the process's ownership: the state changes and, while this process owns the account, the
/// owner's writer feed. `OwnershipCoordinator` is the production source; tests script handovers.
nonisolated package protocol OwnerFeedSource: Sendable {
    /// A fresh subscription to every account's ownership changes.
    func stateChanges() -> TrackedStream<OwnershipChange>
    /// `account`'s owner feed while this process owns it.
    func ownerFeed(of account: AccountKey) async -> OwnerFeedLookup
}

/// Whether this process owns an account, with the owner's feed when it does.
nonisolated package enum OwnerFeedLookup: Sendable {
    /// This process owns it.
    case owning(OwnerFeed)
    /// Another process owns it, or nobody does.
    case notOwning
}

/// An owner's writer feed and the generation it belongs to.
nonisolated package struct OwnerFeed: Sendable {
    /// The writer's feed.
    package let feed: ChangeFeed
    /// The ownership generation of the writer.
    package let generation: OwnershipGeneration

    /// An owner feed from its parts.
    package init(feed: ChangeFeed, generation: OwnershipGeneration) {
        self.feed = feed
        self.generation = generation
    }
}

/// The production source: the coordinator's state changes and the owned account's runtime feed.
extension OwnershipCoordinator: OwnerFeedSource {
    /// The runtime's feed while this process owns `account`.
    package func ownerFeed(of account: AccountKey) -> OwnerFeedLookup {
        guard let runtime = runtime(of: account) else {
            return .notOwning
        }
        return .owning(OwnerFeed(feed: runtime.feed, generation: runtime.generation))
    }
}

/// Process signals whose first incoming subscription was taken at construction, so the watcher that reads it later
/// still gets every signal posted since; later subscriptions are the underlying signals' own.
nonisolated private final class PresubscribedSignals: ProcessSignals {
    /// The underlying signals.
    private let base: any ProcessSignals
    /// The subscription taken at construction, until it is handed out.
    private let first: Mutex<TrackedStream<ProcessSignal>?>

    /// Subscribes to `base` now.
    init(_ base: any ProcessSignals) {
        self.base = base
        first = Mutex(base.incoming())
    }

    /// Posts through the underlying signals.
    func post(_ signal: ProcessSignal) {
        base.post(signal)
    }

    /// The subscription taken at construction the first time, a fresh one afterwards.
    func incoming() -> TrackedStream<ProcessSignal> {
        first.withLock { taken in
            defer { taken = nil }
            return taken
        } ?? base.incoming()
    }
}
