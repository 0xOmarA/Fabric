import FabricCore
@testable import FabricRuntime
import FabricStore
import Synchronization
import Testing

/// The yield escalation's guard (backbone 3.3, PN 1.3.3): a lock holder recorded as the agent or as a test host is
/// left to the holder probe, which alone decides whether `SIGTERM` is sent; a holder recorded as the app is never
/// probed or signalled.
struct HolderEscalationTests {
    /// For each recorded role, the probe that confirms the headless role is asked about the holder and terminates it
    /// exactly when the role may be the headless one.
    @Test(arguments: [EscalatedHolder.agent, .host, .app])
    func escalationLeavesOnlyAgentAndHostHoldersToTheProbe(holder: EscalatedHolder) async throws {
        // Arrange
        let probe = ConfirmingProbe()
        let record = HolderRecord.recorded(HolderIdentity(pid: 4_242, role: holder.role, build: try BuildNumber(1), instance: .current))

        // Act
        await OwnershipCoordinator.terminate(record, probe: probe)

        // Assert
        #expect(probe.identified == holder.expectedCalls)
        #expect(probe.terminated == holder.expectedCalls)
    }
}

/// A recorded holder role and the probe calls its escalation makes.
enum EscalatedHolder: Sendable, CustomTestStringConvertible {
    /// The production background agent.
    case agent
    /// A `FabricHost` of any role (PN 4.4); only its probe can tell an agent host.
    case host
    /// The app, which is never signalled.
    case app

    /// The holder's recorded role.
    var role: ProcessRole {
        switch self {
        case .agent: .agent
        case .host: .host
        case .app: .app
        }
    }

    /// The pids the probe is asked about and told to terminate.
    var expectedCalls: [Int32] {
        switch self {
        case .agent, .host: [4_242]
        case .app: []
        }
    }

    /// The name in test results.
    var testDescription: String {
        switch self {
        case .agent: "agent"
        case .host: "host"
        case .app: "app"
        }
    }
}

/// A probe that confirms every pid as the headless role and records the calls.
final class ConfirmingProbe: HolderProbe {
    /// The pids identified, in order.
    private let identifiedPids = Mutex<[Int32]>([])
    /// The pids terminated, in order.
    private let terminatedPids = Mutex<[Int32]>([])

    /// The pids identified so far.
    var identified: [Int32] {
        identifiedPids.withLock { $0 }
    }

    /// The pids terminated so far.
    var terminated: [Int32] {
        terminatedPids.withLock { $0 }
    }

    /// Records `pid` and confirms it.
    func identify(pid: Int32) async -> ProbedProcess {
        identifiedPids.withLock { $0.append(pid) }
        return .headlessRole
    }

    /// Records `pid`.
    func terminate(pid: Int32) async {
        terminatedPids.withLock { $0.append(pid) }
    }
}
