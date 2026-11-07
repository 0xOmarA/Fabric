import FabricAccount
import FabricAgentAccess
@testable import FabricAgentRole
import FabricCore
import FabricMCP
import FabricNotify
import FabricRuntime
import FabricStore
import FabricTestScratch
import FabricTestScratchTesting
import FabricTestTime
import Synchronization
import Testing

/// The agent's own choices for agent access (agent access 2.1, 2.4, 2.6): the parts `AgentAccessComposition.parts`
/// picks for the headless role over a test's listener, Keychain and presenter, and the demand sink that hands the
/// published demand to the lifecycle, which applies it to `ServingStanding`. The XPC listener, the login Keychain and
/// the listener's start stay with the opt-in AA 0.4 platform checks.
@Suite(.scratchDirectory)
struct AgentAccessPartsTests {
    /// A demand published through `LifecycleDemandSink` arrives in the lifecycle's feed as `demandChanged` with the set,
    /// and the lifecycle serving on demand applies it: the runtime owns exactly the demanded account, silently.
    @Test func demandPublishedThroughTheSinkReachesTheServingStanding() async throws {
        // Arrange
        let alice = try AccountKey("aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa")
        let rig = LifecycleRig([.read(.serving(.onDemand))])
        let feed = AgentEventFeed()
        let sink = LifecycleDemandSink(events: feed)
        let lifecycle = AgentLifecycle(parts: rig.parts)

        // Act
        await sink.publish([alice])
        feed.send(.terminate)
        let exit = await lifecycle.run(feed.events)

        // Assert
        #expect(exit == .terminated)
        #expect(rig.runtimes.appliedPlans == [OwnershipPlan(scope: .only([alice]), posting: .silent)])
    }

    /// The headless role's parts: production's catalog entries, the standard rate limits, the grant anchor read from the
    /// launch namespace's anchor item in the given Keychain, the demand going to the given lifecycle feed and the
    /// running build the catalog summary names.
    @Test func agentChoosesProductionPartsForItsRole() async throws {
        // Arrange
        let time = ManualTimeSource()
        let episode = try await AgentEpisodeFixture.parts(named: "access-parts", time: time.timeSource)
        let preferences = try await DevicePreferences.open(episode.paths, profile: .agent, signals: episode.signals)
        let feed = AgentEventFeed()
        let runtimes = try AgentRuntimes(parts: episode, safetyPasses: feed)
        let keychain = OneItemKeychain()
        let alice = try AccountKey("aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa")

        // Act
        let parts = try await AgentAccessComposition.parts(
            of: episode, preferences: preferences, accounts: runtimes.accounts, events: feed, listener: SilentListener(), keychain: keychain,
            presenter: FixedPermissionPresenter(.alertsOff))
        let anchorBefore = try await parts.grantAnchor.contents()
        keychain.store([0xFF], at: episode.options.namespace.grantAnchorItem)
        let anchorAfter = try await parts.grantAnchor.contents()
        await parts.demand.publish([alice])
        feed.send(.terminate)
        var events = feed.events.makeAsyncIterator()
        let firstEvent = await events.next()

        // Assert
        let chosen = try AccessCatalog(entries: parts.catalog)
        let production = try AccessCatalog(entries: AccessCatalog.productionEntries)
        #expect(chosen.tools.map(\.descriptor.name) == production.tools.map(\.descriptor.name))
        #expect(chosen.eventKinds.map(\.name) == production.eventKinds.map(\.name))
        #expect(parts.rates == .standard)
        #expect(anchorBefore == .missing)
        #expect(anchorAfter == .unreadable)
        #expect(firstEvent == .demandChanged([alice]))
        #expect(parts.build == episode.build)
    }
}

/// A Keychain in memory, one value per item name, which the test also writes directly as another process would.
final class OneItemKeychain: KeychainBackend {
    /// The items.
    private let items = Mutex<[KeychainItemName: [UInt8]]>([:])

    /// An empty Keychain.
    init() {}

    /// Stores `bytes` as the value of `item`, as another process would.
    func store(_ bytes: [UInt8], at item: KeychainItemName) {
        items.withLock { $0[item] = bytes }
    }

    /// The item's value, or `itemNotFound`.
    func read(_ item: KeychainItemName) -> KeychainRead {
        guard let bytes = items.withLock({ $0[item] }) else {
            return .failed(.itemNotFound)
        }
        return .found(SecretBytes(bytes))
    }

    /// Adds the item unless it exists.
    func add(_ item: KeychainItemName, value: SecretBytes) -> KeychainStatus {
        let bytes = value.withSecretBytes { Array($0) }
        return items.withLock { items in
            guard items[item] == nil else {
                return .duplicateItem
            }
            items[item] = bytes
            return .success
        }
    }

    /// Replaces the value of an existing item.
    func update(_ item: KeychainItemName, value: SecretBytes) -> KeychainStatus {
        let bytes = value.withSecretBytes { Array($0) }
        return items.withLock { items in
            guard items[item] != nil else {
                return .itemNotFound
            }
            items[item] = bytes
            return .success
        }
    }

    /// Deletes the item.
    func delete(_ item: KeychainItemName) -> KeychainStatus {
        items.withLock { $0.removeValue(forKey: item) == nil ? .itemNotFound : .success }
    }
}

/// A listener no connection ever arrives on.
struct SilentListener: MCPListener {
    /// A stream that never yields.
    func connections() -> AsyncStream<any MCPConnection> {
        AsyncStream { _ in }
    }
}
