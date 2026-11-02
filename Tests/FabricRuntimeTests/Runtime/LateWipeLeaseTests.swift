import FabricAccount
import FabricCore
import FabricRuntime
import FabricStore
import FabricTestScratchTesting
import FabricTestTime
import Foundation
import Testing

/// C66 with both processes' logout journals running (EI 1.11, PN 1.3.2): the first process's wipe takes the lease
/// through its coordinator and retires the account directory under it; the other process's journal asks its own
/// coordinator for the wipe lease after the retirement or while the first one still holds the lock. Either way the
/// late lease reports `alreadyWiped` and the account directory stays gone: the late process's `owner.lock` never brings
/// it back, which would leave a directory no journal finishes. Each test runs with the app first and with the agent
/// first. The processes are the production process runtimes of both roles on one data root; their ownership loops do
/// not run, so neither owns the account, as after `stoppingOwners`. The store finished its first sync, so the agent's
/// lease is not refused for a store it may not own.
@Suite(.scratchDirectory)
struct LateWipeLeaseTests {
    /// The second process asks for the lease after the first one retired the directory and released its lease.
    @Test(arguments: [WipeOrder.appFirst, .agentFirst])
    func aWipeLeaseAskedForAfterTheRetirementReportsTheDirectoryWipedAndCreatesNothing(order: WipeOrder) async throws {
        // Arrange
        let time = ManualTimeSource()
        let unit = try await RuntimeUnit.make(role: .agent, time: time.timeSource)
        let account = try await unit.signIn()
        try await unit.writeAsOwner(of: account.key) { txn throws(StoreFailure) in try txn.setLifecycle(.initialized) }
        let pair = try WipingPair(unit, order: order)
        let first = try await pair.first.coordinator.acquireForWipe(account.key)
        try pair.retire(account.key)
        await first.release()

        // Act
        let late = await pair.second.wipeLease(of: account.key, time: time).value

        // Assert
        #expect(late == .refused(.alreadyWiped))
        #expect(!unit.storeExists(account.key))
    }

    /// The second process asks for the lease while the first one holds it, retires the directory and releases it: the
    /// waiting lease then reports the directory wiped instead of locking the tombstone or creating the directory again.
    @Test(arguments: [WipeOrder.appFirst, .agentFirst])
    func aWipeLeaseWaitingWhileTheOtherProcessRetiresReportsTheDirectoryWiped(order: WipeOrder) async throws {
        // Arrange
        let time = ManualTimeSource()
        let unit = try await RuntimeUnit.make(role: .agent, time: time.timeSource)
        let account = try await unit.signIn()
        try await unit.writeAsOwner(of: account.key) { txn throws(StoreFailure) in try txn.setLifecycle(.initialized) }
        let pair = try WipingPair(unit, order: order)
        let first = try await pair.first.coordinator.acquireForWipe(account.key)
        let waiting = pair.second.wipeLease(of: account.key, time: time)
        await time.settle()

        // Act
        try pair.retire(account.key)
        await first.release()
        let late = await waiting.value

        // Assert
        #expect(late == .refused(.alreadyWiped))
        #expect(!unit.storeExists(account.key))
    }
}

/// Which process's journal takes the wipe lease first.
enum WipeOrder: Sendable, CustomTestStringConvertible {
    /// The app's, then the agent's.
    case appFirst
    /// The agent's, then the app's.
    case agentFirst

    /// The order as test output names it.
    var testDescription: String {
        switch self {
        case .appFirst: "app first"
        case .agentFirst: "agent first"
        }
    }
}

/// What a wipe lease request came to.
enum WipeLeaseAnswer: Sendable, Equatable {
    /// A lease was handed out (and released at once).
    case granted
    /// The coordinator refused.
    case refused(WipeLeaseFailure)
}

/// The two processes of a late-lease test, in the order they ask for the wipe lease, and the data root's wipe.
private struct WipingPair {
    /// The process whose journal wipes first.
    let first: ProcessRuntime
    /// The process whose journal asks second.
    let second: ProcessRuntime
    /// The data root.
    let paths: FabricPaths

    /// The app's and the agent's process runtimes over `unit`'s data root, ordered as `order` says.
    init(_ unit: RuntimeUnit, order: WipeOrder) throws {
        let agent = try unit.processRuntime()
        let app = try ProcessRuntime(environment: unit.otherProcess(role: .app), agentStatus: .none, logouts: unit.logouts)
        switch order {
        case .appFirst:
            first = app
            second = agent
        case .agentFirst:
            first = agent
            second = app
        }
        paths = unit.paths
    }

    /// Moves `account`'s directory to its tombstone in one rename, as the first journal's `wipingLocal` does under its
    /// lease (`LocalWipe.retireDirectory`).
    func retire(_ account: AccountKey) throws {
        let directory = StoreLocation(root: paths, account: account).paths.directory
        try FileManager.default.moveItem(at: directory, to: LocalWipe(paths: paths).tombstone(of: account))
    }
}

extension ProcessRuntime {
    /// Asks this process's coordinator for `account`'s wipe lease as a tracked task of `time`, releasing a lease it gets.
    fileprivate nonisolated func wipeLease(of account: AccountKey, time: ManualTimeSource) -> Task<WipeLeaseAnswer, Never> {
        let coordinator = coordinator
        return time.activity.root("test.wipeLease") {
            do throws(WipeLeaseFailure) {
                let lease = try await coordinator.acquireForWipe(account)
                await lease.release()
                return .granted
            } catch {
                return .refused(error)
            }
        }
    }
}
