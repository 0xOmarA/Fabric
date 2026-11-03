import FabricAccount
import FabricCore
import FabricRuntime
import FabricStore
import FabricTestScratchTesting
import FabricTestTime
import Testing

/// What other parts of the process keep over a lease (`AccountRuntime.leaseScoped`; PN 1.15, MP14): one value per
/// lease shared by every caller, dropped when the lease's teardown begins even while something still holds the
/// runtime, and never attached to a lease that ended; after a handover the census finds nothing of a lease that kept
/// a value over its writer and feed (the host's `paginate` line kept its controller that way and leaked them).
@Suite(.scratchDirectory)
struct LeaseScopedTests {
    /// Two callers of one lease get the same value, built once (DC 7.4's one controller per account).
    @Test func twoCallersOfOneLeaseShareTheValueBuiltOnce() async throws {
        // Arrange
        let time = ManualTimeSource()
        let unit = try await RuntimeUnit.make(role: .agent, time: time.timeSource)
        let account = try await unit.signIn()
        try await unit.writeAsOwner(of: account.key) { txn throws(StoreFailure) in try txn.setLifecycle(.initialized) }
        let runtime = try unit.processRuntime()
        let recorder = OwnershipRecorder(runtime.coordinator, account: account.key)
        let running = time.activity.root("test.runtime") { await runtime.run() }
        await recorder.waitForOwning()
        let owner = try #require(await runtime.coordinator.runtime(of: account.key))
        var builds = 0

        // Act
        let first = owner.leaseScoped(LeaseProbe.self) {
            builds += 1
            return LeaseProbe(of: owner)
        }
        let second = owner.leaseScoped(LeaseProbe.self) {
            builds += 1
            return LeaseProbe(of: owner)
        }
        await runtime.quit(.terminating)
        await running.value

        // Assert
        #expect(builds == 1)
        #expect(first.probe.map(ObjectIdentifier.init) == second.probe.map(ObjectIdentifier.init))
        #expect(first.probe != nil)
    }

    /// A runtime still held after its lease ended (a control line or a timeline demand in flight) no longer keeps the
    /// value built over its lease, and a later call answers `leaseEnded` without building one.
    @Test func aLeasesValueIsReleasedWhenTheLeaseEndsThoughItsRuntimeIsHeld() async throws {
        // Arrange
        let time = ManualTimeSource()
        let unit = try await RuntimeUnit.make(role: .agent, time: time.timeSource)
        let account = try await unit.signIn()
        try await unit.writeAsOwner(of: account.key) { txn throws(StoreFailure) in try txn.setLifecycle(.initialized) }
        let runtime = try unit.processRuntime()
        let recorder = OwnershipRecorder(runtime.coordinator, account: account.key)
        let running = time.activity.root("test.runtime") { await runtime.run() }
        await recorder.waitForOwning()
        let owner = try #require(await runtime.coordinator.runtime(of: account.key))
        let watched = WeakProbe(owner.leaseScoped(LeaseProbe.self) { LeaseProbe(of: owner) }.probe)
        var buildsAfterTheEnd = 0

        // Act
        await runtime.quit(.terminating)
        await running.value
        let afterTheEnd = owner.leaseScoped(LeaseProbe.self) {
            buildsAfterTheEnd += 1
            return LeaseProbe(of: owner)
        }

        // Assert
        #expect(watched.wasAttached)
        #expect(watched.isAlive == false)
        #expect(afterTheEnd.probe == nil)
        #expect(buildsAfterTheEnd == 0)
    }

    /// A lease that kept a value over its writer and feed, then a yield and a new acquisition: once the second lease
    /// owns the account the census lists it alone, so nothing of the first lease outlived it.
    @Test func aLeaseThatKeptAValueLeavesNothingBehindAfterAHandover() async throws {
        // Arrange
        let time = ManualTimeSource()
        let unit = try await RuntimeUnit.make(role: .agent, time: time.timeSource)
        let account = try await unit.signIn()
        try await unit.writeAsOwner(of: account.key) { txn throws(StoreFailure) in try txn.setLifecycle(.initialized) }
        let runtime = try unit.processRuntime()
        let recorder = OwnershipRecorder(runtime.coordinator, account: account.key)
        let running = time.activity.root("test.runtime") { await runtime.run() }
        await recorder.waitForOwning()
        let attached = await WeakProbe.attaching(to: account.key, of: runtime.coordinator)
        let first = unit.environment.census.snapshot()

        // Act
        await runtime.coordinator.yield(account.key, reason: .requested)
        await recorder.waitFor { state in
            if case .owning(let generation) = state, first.allSatisfy({ generation > $0.generation }) {
                return true
            }
            return false
        }
        let afterHandover = unit.environment.census.snapshot()
        await runtime.quit(.terminating)
        await running.value

        // Assert
        #expect(attached.wasAttached)
        #expect(attached.isAlive == false)
        #expect(afterHandover.count == 1)
        #expect(afterHandover.first?.standing == .current)
        #expect(afterHandover.first.map { lease in first.allSatisfy { lease.generation > $0.generation } } == true)
    }
}

/// A value built over a lease's owner components, as a pagination controller is: it holds the writer and the feed.
private final class LeaseProbe: Sendable {
    /// The lease's writer.
    let writer: FencedWriter
    /// The lease's change feed.
    let feed: ChangeFeed

    /// A probe over `owner`'s lease.
    init(of owner: AccountRuntime) {
        writer = owner.writer
        feed = owner.feed
    }
}

extension LeaseScoped where Value == LeaseProbe {
    /// The probe of a current lease, `nil` once the lease ended.
    fileprivate var probe: LeaseProbe? {
        switch self {
        case .current(let probe): probe
        case .leaseEnded: nil
        }
    }
}

/// A probe watched without keeping it alive.
private final class WeakProbe: Sendable {
    /// The probe, `nil` once deallocated.
    private weak let probe: LeaseProbe?
    /// Whether a probe was attached at all, so a watch of nothing never passes as a released probe.
    let wasAttached: Bool

    /// Watches `probe`.
    init(_ probe: LeaseProbe?) {
        self.probe = probe
        wasAttached = probe != nil
    }

    /// Whether the probe is still allocated.
    var isAlive: Bool {
        probe != nil
    }

    /// Attaches a probe to the lease `coordinator` holds for `account` and watches it, keeping no reference to the
    /// runtime or the probe past the call.
    static func attaching(to account: AccountKey, of coordinator: OwnershipCoordinator) async -> WeakProbe {
        guard let owner = await coordinator.runtime(of: account) else {
            return WeakProbe(nil)
        }
        return WeakProbe(owner.leaseScoped(LeaseProbe.self) { LeaseProbe(of: owner) }.probe)
    }
}
