package import FabricAccount
package import FabricCore
package import FabricRuntime
package import FabricStore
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
/// At each switch it publishes one coarse record when the store moved since the UI last looked, so a commit that
/// landed between the two sources is never lost; a lost wakeup costs latency, never correctness.
///
/// ```swift
/// let relay = AccountFeedRelay(account: key, coordinator: runtime.coordinator, readers: pool, feed: uiFeed, signals: signals, clock: clock)
/// group.addTask { await relay.run() }
/// ```
package actor AccountFeedRelay {
    /// The account.
    private let account: AccountKey
    /// The ownership coordinator, for the owner's feed.
    private let coordinator: OwnershipCoordinator
    /// The UI's reader pool.
    private let readers: ReaderPool
    /// The UI feed the models subscribe to.
    private let feed: ChangeFeed
    /// The cross-process wakeups.
    private let signals: any ProcessSignals
    /// The store's sealing key, whose late arrival refreshes the window.
    private let sealing: AccountSealingKey
    /// The watcher's safety-net clock.
    private let clock: any Clock<Duration>
    /// Records republished from owners (tests and diagnostics).
    package private(set) var relayed = 0
    /// Coarse records published at switches (tests and diagnostics).
    package private(set) var catchUps = 0

    /// A relay of `account` into `feed`.
    package init(
        account: AccountKey, coordinator: OwnershipCoordinator, readers: ReaderPool, feed: ChangeFeed, signals: any ProcessSignals,
        sealing: AccountSealingKey, clock: any Clock<Duration>
    ) {
        self.account = account
        self.coordinator = coordinator
        self.readers = readers
        self.feed = feed
        self.signals = signals
        self.sealing = sealing
        self.clock = clock
    }

    /// Follows the account's ownership and its sealing key until the calling task is cancelled.
    package func run() async {
        let keys = sealing.availabilityChanges()
        await withTaskGroup(of: Void.self) { group in
            group.addTask { await self.followOwnership() }
            group.addTask {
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
        var seen = await currentVersion()
        while !Task.isCancelled {
            /* A fresh subscription each round, taken before the ownership is read, so no change between the read and
               the wait is missed; a stream whose consumer was cancelled has ended and cannot be read again. */
            let changes = coordinator.stateChanges()
            if let runtime = await coordinator.runtime(of: account) {
                seen = await relayOwner(runtime, since: seen, until: changes)
            } else {
                seen = await watch(since: seen, until: changes)
            }
        }
    }

    /// Republishes the owner's records until this process stops owning; returns the version last published.
    private func relayOwner(_ runtime: AccountRuntime, since seen: StoreVersion?, until changes: AsyncStream<OwnershipChange>) async -> StoreVersion? {
        let subscription = runtime.feed.subscribeToEveryCommit()
        await catchUp(since: seen)
        let account = account
        let generation = runtime.generation
        let feed = feed
        await withTaskGroup(of: Void.self) { group in
            group.addTask {
                for await _ in subscription.wakeups {
                    let records = subscription.drain()
                    for record in records {
                        feed.publish(record)
                    }
                    await self.count(relayed: records.count)
                }
            }
            group.addTask {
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
        return await currentVersion()
    }

    /// Runs the cross-process watcher until this process owns the account; returns the version last seen.
    private func watch(since seen: StoreVersion?, until changes: AsyncStream<OwnershipChange>) async -> StoreVersion? {
        await catchUp(since: seen)
        guard let baseline = await currentVersion() else {
            await waitForOwnership(changes)
            return nil
        }
        let watcher = CrossProcessCommitWatcher(readers: readers, feed: feed, signals: signals, account: account, clock: clock, baseline: baseline)
        await withTaskGroup(of: Void.self) { group in
            group.addTask { await watcher.run() }
            group.addTask { await self.waitForOwnership(changes) }
            await group.next()
            group.cancelAll()
        }
        return await currentVersion()
    }

    /// Returns when this process owns the account.
    private func waitForOwnership(_ changes: AsyncStream<OwnershipChange>) async {
        if await coordinator.runtime(of: account) != nil {
            return
        }
        for await change in changes where change.account == account {
            if case .owning = change.state {
                return
            }
        }
    }

    /// Publishes one coarse record when the store moved past `seen`.
    private func catchUp(since seen: StoreVersion?) async {
        guard let now = await currentVersion(), now != seen else {
            return
        }
        feed.publish(CommitRecord(commitSeq: now.commitSeq, generation: now.generation, origin: .otherProcess, changes: .everything))
        catchUps += 1
    }

    /// Publishes one coarse record at the store's current version, so every model reads again.
    private func refreshAll() async {
        guard let now = await currentVersion() else {
            return
        }
        feed.publish(CommitRecord(commitSeq: now.commitSeq, generation: now.generation, origin: .otherProcess, changes: .everything))
        catchUps += 1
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

    /// Adds republished records to the count.
    private func count(relayed records: Int) {
        relayed += records
    }
}
