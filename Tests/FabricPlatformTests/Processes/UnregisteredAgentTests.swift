import AppKit
import FabricAPI
import FabricAccount
import FabricCore
import FabricNotify
import FabricPlatform
import FabricRuntime
import FabricStore
import FabricTestScratch
import FabricTestScratchTesting
import FabricTestStore
import FabricTestTime
import Foundation
import Synchronization
import Testing

/// The headless role is no application LaunchServices knows (`AgentRole` never creates `NSApplication`), so the registrar
/// recognises a healthy one through the production probe's reading of the kernel: it is accepted as live and never
/// removed and loaded again.
@Suite(.scratchDirectory)
struct UnregisteredAgentTests {
    /// A registered item whose agent runs, reports `running` for this build and is unknown to LaunchServices is accepted
    /// at once by the registrar with the production probe; nothing is unregistered or registered.
    @Test func aHealthyAgentLaunchServicesDoesNotKnowIsKeptAndAccepted() async throws {
        // Arrange
        let agent = try ProbeChild.startWaiting(arguments: [LaunchRole.agentArgument])
        defer { agent.process.terminate() }
        let pid = agent.process.processIdentifier
        try #require(NSRunningApplication(processIdentifier: pid) == nil)
        let parts = try await RegistrarParts.make()
        try await parts.addAccount()
        try await parts.preferences.writeStamp(RegistrarParts.own)
        try await parts.agentStatus.writeStatus(
            AgentStatus(
                build: RegistrarParts.build, diskBuild: RegistrarParts.build, pid: pid, instance: Array(repeating: 5, count: 16), phase: .running,
                authorization: .authorized))
        let launchd = EnabledItem()
        let time = ManualTimeSource()
        let registrar = AgentRegistrar(
            registration: launchd, preferences: parts.preferences, accounts: parts.registry, agentStatus: parts.agentStatus,
            probe: RunningProcessProbe(executable: ProbeChild.shell), own: RegistrarParts.own, time: time.timeSource)
        let reconciling = time.activity.root("test.reconcile") { () async -> Result<RegistrationState, RegistrarFailure> in
            do throws(RegistrarFailure) {
                return .success(try await registrar.reconcile())
            } catch {
                return .failure(error)
            }
        }

        // Act
        await time.settle()
        await time.advance(by: VerificationTiming.production.bound)
        await time.advance(by: VerificationTiming.production.bound)
        let state = await reconciling.value

        // Assert
        #expect(state == .success(.running(AgentInstance(pid: pid, build: RegistrarParts.build))))
        #expect(launchd.calls.isEmpty)
    }
}

/// The registrar's stores on a scratch data root.
struct RegistrarParts {
    /// This copy's build.
    static let build = BuildStamp(bytes: Array(repeating: 7, count: 16))
    /// This copy's stamp.
    static let own = RegistrationStamp(build: build, path: BundlePath(stored: "/Applications/Fabric.app"))

    /// The registry.
    let registry: AccountRegistry
    /// The device preferences.
    let preferences: DevicePreferences
    /// The agent's status store.
    let agentStatus: AgentStatusStore

    /// The parts, opened on a new scratch root.
    static func make() async throws -> RegistrarParts {
        let paths = FabricPaths(root: try TestScratch.newFolder(named: "unregistered-agent"))
        let registry = try await AccountRegistry.open(
            paths, writer: .app, profile: .host, signals: LocalOnlySignals(), modules: try SchemaModuleSet.registryWithDevicePreference)
        let preferences = try await DevicePreferences.open(paths, profile: .host, signals: LocalOnlySignals())
        let agentStatus = try await AgentStatusStore.open(paths, profile: .host)
        return RegistrarParts(registry: registry, preferences: preferences, agentStatus: agentStatus)
    }

    /// Adds an `active` account, so the agent is wanted.
    func addAccount() async throws {
        let account = try AccountKey(UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased())
        let row = try await registry.create(
            NewRegistration(
                key: account, userId: try UserId("@alice:fabric.test"), deviceId: try DeviceId("REGISTRARDEV"),
                homeserver: try HomeserverURL(validating: "https://registrar.invalid")))
        guard case .applied(let creating) = try await registry.transition(account, from: row.sequence, to: .creating(.creatingStore)),
            case .applied = try await registry.transition(account, from: creating.sequence, to: .active)
        else {
            Issue.record("the account could not be made active")
            return
        }
    }
}

/// A background item that is registered and allowed: it records every call made to it.
final class EnabledItem: AgentRegistration {
    /// The calls, by name.
    private let log = Mutex<[String]>([])

    /// The calls so far.
    var calls: [String] {
        log.withLock { $0 }
    }

    /// Registered and allowed.
    func status() async -> AgentRegistrationStatus {
        .enabled
    }

    /// Records the call.
    func register() async throws(AgentRegistrationError) {
        log.withLock { $0.append("register") }
    }

    /// Records the call.
    func unregister() async throws(AgentRegistrationError) {
        log.withLock { $0.append("unregister") }
    }

    /// Records the call.
    func openLoginItemsSettings() async {
        log.withLock { $0.append("openLoginItemsSettings") }
    }
}
