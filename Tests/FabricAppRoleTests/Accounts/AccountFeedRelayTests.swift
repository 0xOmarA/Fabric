import FabricAccount
import FabricAppRole
import FabricCore
@testable import FabricRuntime
import FabricStore
import FabricTestScratchTesting
import FabricTestStore
import FabricTestTime
import Foundation
import Synchronization
import Testing

/// The account feed relay across ownership changes (backbone 2.5, 3.4; ES 1.8.3): a commit the next owner makes while
/// the relay switches sources reaches the UI feed, so the window never stays stale until the next commit.
///
/// Over a real account store (`AppScene`), real fenced writers for this process's owner and for the agent, and a
/// scripted ownership source; the relay runs as a tracked task of the scene's manual clock, every wait settles the scene
/// on an event (the relay's watcher starts, the UI feed's records) and fails when the scene comes to rest without it,
/// and the handover's timing is fixed by the order of the test's steps, never by sleeps.
@MainActor
@Suite(.scratchDirectory)
struct AccountFeedRelayTests {
    /// The agent takes over and commits its first sync batch after this process's writer released and before the
    /// relay's watcher starts, with its `storeCommitted` signal posted while nothing subscribed: the relay compares the
    /// store with the version the UI feed last carried (the owner's relayed record), not with a version read after the
    /// owner relay ended, so it publishes the agent's commit before the watcher runs.
    @Test func agentCommitDuringTheHandoverReachesTheUIFeed() async throws {
        // Arrange
        let rig = try await RelayRig.make()
        let lease = try await FileLeaseAcquirer(modules: try AccountComposition.accountModules()).acquire(rig.store, as: .app, wait: .immediate)
        let measure = CensusMeasure.live(CensusName("feed.subscribers"))
        let census = rig.feed.census
        let baseline = census.snapshot()[measure]
        let ownerFeed = ChangeFeed(census: census)
        let generation = lease.generation
        let writer = try FencedWriter(store: rig.store, lease: lease, registry: .empty, sealing: rig.sealing, feed: ownerFeed)
        rig.ownership.own(OwnerFeed(feed: ownerFeed, generation: generation))
        let relay = rig.relay(position: await FeedPosition.current(of: rig.readers))
        let running = rig.start(relay)
        await rig.scene.settle { ownerFeed.subscriberCount == 1 }
        let owning = census.snapshot()[measure]
        let owned = try await writer.write(.commandImport(TraceID.random()), context: AppScene.context) { _ throws(StoreFailure) in }
        _ = await rig.waitForRecord(at: owned.record.version)

        // Act
        let stale = rig.feed.latch { $0 == owned.record }
        ownerFeed.publish(owned.record)
        let invalidated = stale.isSet
        let forwarded = rig.ui.drain()
        stale.cancel()
        await writer.release()
        try await rig.scene.writeAsOwner(of: rig.account, projections: false) { _ throws(StoreFailure) in }
        rig.signals.post(.storeCommitted(rig.account))
        let agentVersion = await FeedPosition.current(of: rig.readers)
        rig.ownership.handOver(rig.account)
        await rig.untilWatcherStarted(relay)
        let watching = census.snapshot()[measure]
        ownerFeed.publish(owned.record)
        let carried = rig.ui.drain().map { FeedPosition.seen($0.version) }
        let position = await relay.position
        running.cancel()
        await running.value

        // Assert
        #expect(invalidated)
        #expect(forwarded == [owned.record])
        #expect(!carried.contains(.seen(owned.record.version)))
        #expect(carried.contains(agentVersion))
        #expect(position == agentVersion)
        #expect(baseline == 1)
        #expect(owning == baseline + 1)
        #expect(watching == baseline)
        #expect(census.snapshot()[measure] == baseline)
    }

    /// The agent commits after the surface read the store's version for the window's models and before the relay
    /// starts: the relay's first catch-up compares with the version the models read, so the commit is published.
    @Test func commitBetweenSurfaceOpenAndRelayStartReachesTheUIFeed() async throws {
        // Arrange
        let rig = try await RelayRig.make()
        let opened = await FeedPosition.current(of: rig.readers)
        try await rig.scene.writeAsOwner(of: rig.account, projections: false) { _ throws(StoreFailure) in }
        rig.signals.post(.storeCommitted(rig.account))
        let agentVersion = await FeedPosition.current(of: rig.readers)
        let relay = rig.relay(position: opened)

        // Act
        let running = rig.start(relay)
        await rig.untilWatcherStarted(relay)
        let carried = rig.ui.drain().map { FeedPosition.seen($0.version) }
        running.cancel()
        await running.value

        // Assert
        #expect(opened != agentVersion)
        #expect(carried == [agentVersion])
    }

    /// While the agent owns, a commit whose signal arrives once the watcher runs is published once, by the watcher and
    /// not as a catch-up, and the relay's position follows it, so the next switch compares with that commit.
    @Test func watcherRecordMovesTheFeedPosition() async throws {
        // Arrange
        let rig = try await RelayRig.make()
        let relay = rig.relay(position: await FeedPosition.current(of: rig.readers))
        let running = rig.start(relay)
        await rig.untilWatcherStarted(relay)

        // Act
        try await rig.scene.writeAsOwner(of: rig.account, projections: false) { _ throws(StoreFailure) in }
        rig.signals.post(.storeCommitted(rig.account))
        let agentVersion = await FeedPosition.current(of: rig.readers)
        let carried = await rig.waitForRecord(at: agentVersion)
        let position = await relay.position
        let catchUps = await relay.catchUps
        running.cancel()
        await running.value

        // Assert
        #expect(carried == [agentVersion])
        #expect(position == agentVersion)
        #expect(catchUps == 0)
    }
}

/// One account store with a UI reader pool and feed, scripted ownership and signals.
@MainActor
private struct RelayRig {
    /// The scene the account lives in.
    let scene: AppScene
    /// The account.
    let account: AccountKey
    /// Its store.
    let store: StoreLocation
    /// Its sealing key.
    let sealing: AccountSealingKey
    /// The UI's reader pool.
    let readers: ReaderPool
    /// The UI feed.
    let feed: ChangeFeed
    /// The test's subscription to the UI feed.
    let ui: ChangeSubscription
    /// The scripted ownership.
    let ownership: ScriptedOwnership
    /// The signals of the "other process".
    let signals: BroadcastSignals

    /// A signed-in account, not owned by this process.
    static func make() async throws -> RelayRig {
        let scene = try AppScene()
        let account = try await scene.signIn().key
        let store = StoreLocation(root: scene.paths, account: account)
        let sealing = scene.custodian.sealingKey(for: account)
        let readers = try ReaderPool(store: store, connections: ReaderCount(1), profile: .host, sealing: sealing)
        let feed = ChangeFeed()
        return RelayRig(
            scene: scene, account: account, store: store, sealing: sealing, readers: readers, feed: feed, ui: feed.subscribeToEveryCommit(),
            ownership: ScriptedOwnership(), signals: BroadcastSignals())
    }

    /// A relay over the rig whose models read the store at `position`.
    func relay(position: FeedPosition) -> AccountFeedRelay {
        AccountFeedRelay(
            account: account, ownership: ownership, readers: readers, feed: feed, signals: signals, sealing: sealing, time: scene.time.timeSource,
            position: position)
    }

    /// Runs `relay` as a tracked task of the scene's clock: between events it parks at its tracked waits (the ownership
    /// changes, the signals, the owner feed), so the scene comes to rest while it waits and a wait for what it never
    /// does fails there.
    func start(_ relay: AccountFeedRelay) -> Task<Void, Never> {
        let run: @MainActor () async -> Void = { await relay.run() }
        return scene.time.activity.root("test.relay", operation: run)
    }

    /// Settles the scene until `relay` started its cross-process watcher; a watcher that never starts fails at rest.
    func untilWatcherStarted(_ relay: AccountFeedRelay, sourceLocation: SourceLocation = #_sourceLocation) async {
        await scene.settle(until: { relay.watcherStarts.generation > 0 }, sourceLocation: sourceLocation)
    }

    /// Settles the scene, woken by every commit the UI feed carries, until the UI feed carried a record at `version`;
    /// every position carried until then, or what was carried when the scene came to rest without it (the issue
    /// recorded).
    func waitForRecord(at version: StoreVersion, sourceLocation: SourceLocation = #_sourceLocation) async -> [FeedPosition] {
        await waitForRecord(at: .seen(version), sourceLocation: sourceLocation)
    }

    /// `waitForRecord(at:)` for a feed position.
    func waitForRecord(at position: FeedPosition, sourceLocation: SourceLocation = #_sourceLocation) async -> [FeedPosition] {
        var carried: [FeedPosition] = []
        _ = await scene.committed(feed: feed, sourceLocation: sourceLocation) { () -> Bool? in
            carried += ui.drain().map { FeedPosition.seen($0.version) }
            return carried.contains(position) ? true : nil
        }
        return carried
    }
}

/// Ownership as the test scripts it: owning through an owner feed until `handOver`, then observing.
private final class ScriptedOwnership: OwnerFeedSource {
    /// The owner feed while owning, and the subscribers of state changes.
    private let state = Mutex(ScriptedOwnershipState())

    /// Not owning, no subscriber.
    init() {}

    /// This process owns through `owner` from now on.
    func own(_ owner: OwnerFeed) {
        state.withLock { $0.owner = .owning(owner) }
    }

    /// This process stops owning `account`: every subscriber hears it observes the agent.
    func handOver(_ account: AccountKey) {
        let subscribers = state.withLock { state in
            state.owner = .notOwning
            return state.subscribers
        }
        subscribers.forEach { $0.yield(OwnershipChange(account: account, state: .observing(.lowerPriority))) }
    }

    /// A fresh subscription to the changes.
    func stateChanges() -> TrackedStream<OwnershipChange> {
        let pair = TrackedStream<OwnershipChange>.makeStream()
        state.withLock { $0.subscribers.append(pair.continuation) }
        return pair.stream
    }

    /// The owner feed while owning.
    func ownerFeed(of account: AccountKey) async -> OwnerFeedLookup {
        state.withLock { $0.owner }
    }
}

/// The scripted ownership's state.
private struct ScriptedOwnershipState: Sendable {
    /// Whether this process owns.
    var owner = OwnerFeedLookup.notOwning
    /// The subscribers of changes.
    var subscribers: [TrackedStream<OwnershipChange>.Continuation] = []
}
