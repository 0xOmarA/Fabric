import FabricAccount
import FabricAgentRole
import FabricAppRole
import FabricCore
import FabricHostKit
import FabricNet
import FabricNotify
import FabricRuntime
import FabricStore
import FabricSync
import FabricTestDoubles
import FabricTestScratch
import FabricTestStore
import FabricTestTime
import Foundation
import Synchronization

/// One Mac of a capability test (PLAN W15.2): what the app and the agent, two processes of one user on one machine,
/// share, as macOS gives it to both. The app's composition (`CapabilityApp`) and the agent's (`CapabilityAgent`) are
/// built over it and nothing else, so everything between them (the stores in the data root, the sealing keys in the
/// Keychain, the process signals, the notification centre) is what the two shipping roles use.
///
/// | Shared | Here |
/// |--------|------|
/// | the machine's clocks | one `ManualTimeSource`, which only the server's `Timeline` moves; both compositions are tracked in its activity |
/// | the data root | one scratch folder |
/// | the Keychain | one `MemoryKeychain` under one test-run namespace |
/// | `DistributedNotificationCenter` | `MacSignals`, which carries each role's posts to the other |
/// | the notification centre | one `SharedNotificationCenter` |
/// | the installed bundle | its build and path, which the registration stamp names |
/// | launchd | `CapabilityLaunchd`: Service Management's registration starts the agent, as `RunAtLoad` does |
///
/// A Mac without an agent (`CapabilityMac()`) is what the app's tests that do not need one launch on: registration is
/// skipped, so no agent ever starts.
@MainActor
final class CapabilityMac {
    /// The machine's clocks.
    let time: ManualTimeSource
    /// The data root both roles open.
    let root: URL
    /// The Keychain test run.
    let run: String
    /// The Keychain.
    let keychain: MemoryKeychain
    /// The notification centre both roles' presenters post to.
    let notifications: SharedNotificationCenter
    /// The installed build.
    let build: BuildStamp
    /// The installed bundle's path.
    let bundle: BundlePath
    /// The process signals between the roles.
    let signals: MacSignals
    /// launchd, when the Mac runs an agent.
    let launchd: CapabilityLaunchd?
    /// The Mac's time zone, which a test moves as the system does.
    let zone: CapabilityMacZone

    /// A Mac whose app registers an agent that launchd starts (`withAgent`), or one whose app skips registration, in
    /// time zone `zone` (GMT unless a test places the Mac elsewhere), with its manual wall clock starting at `wallStart`.
    init(withAgent: Bool = false, zone: TimeZone = .gmt, wallStart: ServerInstant = MacClock.reference) throws {
        self.zone = CapabilityMacZone(zone)
        time = ManualTimeSource(macStart: wallStart)
        root = try TestScratch.newFolder(named: "capability-mac")
        run = "w152-\(UUID().uuidString.prefix(8))"
        keychain = MemoryKeychain()
        notifications = SharedNotificationCenter()
        build = BuildStamp(bytes: [15, 2, 1])
        bundle = BundlePath(stored: CapabilityApp.bundlePath)
        signals = MacSignals()
        launchd = withAgent ? CapabilityLaunchd() : nil
    }

    /// The data root's paths.
    var paths: FabricPaths {
        FabricPaths(root: root, cachesRoot: root.appending(path: "Caches", directoryHint: .isDirectory))
    }

    /// The Keychain namespace of the test run.
    var namespace: KeychainNamespace {
        .testRun(run)
    }

    /// The app's registration of the agent: launchd's when the Mac runs an agent, otherwise skipped.
    var registration: RegistrationSetup {
        guard let launchd else {
            return .skipped
        }
        return .reconcile(launchd, own: RegistrationStamp(build: build, path: bundle))
    }

    /// The app's holder probe: launchd's view of the processes when the Mac runs an agent.
    var probe: any HolderProbe {
        launchd ?? NoHolderProbe()
    }

    /// The exchanges the agent has on the wire, which the app's composed host adds to its own: both run on this Mac's
    /// one clock and go through the same listener, so the timeline compares their sum with what the listener holds.
    var agentExchanges: @Sendable () -> Int {
        guard let launchd else {
            return { 0 }
        }
        return { launchd.exchanges() }
    }
}

/// `DistributedNotificationCenter` between the two roles of a Mac (backbone 2.5): what one role's platform end posts
/// reaches the other's subscribers and never its own, as `DistributedProcessSignals` drops a process's own posts. A
/// delivery counts the receiving subscription busy before it runs (`TrackedFanOut`), so the shared clock's settle
/// waits for the other role to handle it.
final class MacSignals: Sendable {
    /// The app's end.
    let app: MacSignalEnd
    /// The agent's end.
    let agent: MacSignalEnd

    /// Two ends, each delivering to the other.
    init() {
        let toApp = TrackedFanOut<ProcessSignal>(buffering: .unbounded)
        let toAgent = TrackedFanOut<ProcessSignal>(buffering: .unbounded)
        app = MacSignalEnd(incoming: toApp, outgoing: toAgent)
        agent = MacSignalEnd(incoming: toAgent, outgoing: toApp)
    }
}

/// One role's end of `MacSignals`.
final class MacSignalEnd: ProcessSignals {
    /// What the other role posts.
    private let incomingSignals: TrackedFanOut<ProcessSignal>
    /// Where this role's posts go.
    private let outgoing: TrackedFanOut<ProcessSignal>

    /// An end reading `incoming` and posting to `outgoing`.
    init(incoming: TrackedFanOut<ProcessSignal>, outgoing: TrackedFanOut<ProcessSignal>) {
        incomingSignals = incoming
        self.outgoing = outgoing
    }

    /// Posts to the other role.
    func post(_ signal: ProcessSignal) {
        outgoing.publish(signal)
    }

    /// The other role's posts from now on.
    func incoming() -> TrackedStream<ProcessSignal> {
        incomingSignals.subscribe()
    }
}

/// launchd and Service Management for one Mac (PN 1.2.3; agent access 2.3): the app's registrar registers the agent's
/// background item here, and registering starts the agent at once, as the shipped plist's `RunAtLoad` does. It is also
/// the app's view of the processes (`HolderProbe`): the agent's status row names this process, which it identifies as
/// the headless role once the agent runs, and it never signals a process.
final class CapabilityLaunchd: AgentRegistration, HolderProbe {
    /// What launchd holds.
    private let state = Mutex(LaunchdState())

    /// Nothing registered.
    init() {}

    /// Starts `agent` whenever the item is registered (now, if it already is).
    func load(_ agent: CapabilityAgent) {
        let start = state.withLock { state -> Bool in
            state.agent = agent
            return state.registered
        }
        if start {
            agent.start()
        }
    }

    /// The registered agent's exchanges on the wire.
    func exchanges() -> Int {
        state.withLock { $0.agent }?.exchanges() ?? 0
    }

    /// Whether the item is registered.
    func status() async -> AgentRegistrationStatus {
        state.withLock { $0.registered } ? .enabled : .notRegistered
    }

    /// Registers the item and starts the agent, as `RunAtLoad` does.
    func register() async throws(AgentRegistrationError) {
        let agent = state.withLock { state -> CapabilityAgent? in
            state.registered = true
            state.registrations += 1
            return state.agent
        }
        agent?.start()
    }

    /// Unregisters the item; the agent keeps running until the test ends it, as `bootout` leaves a process to its stop.
    func unregister() async throws(AgentRegistrationError) {
        state.withLock { $0.registered = false }
    }

    /// Opens nothing.
    func openLoginItemsSettings() async {}

    /// This process is the headless role once the agent runs, as the status row it wrote names it.
    func identify(pid: Int32) async -> ProbedProcess {
        guard pid == ProcessInfo.processInfo.processIdentifier, state.withLock({ $0.agent })?.isRunning == true else {
            return .notRunning
        }
        return .headlessRole
    }

    /// Signals nothing: the processes of a test are never killed.
    func terminate(pid: Int32) async {}
}

/// launchd's state.
private struct LaunchdState {
    /// Whether the background item is registered.
    var registered = false
    /// How many times it was registered.
    var registrations = 0
    /// The agent it starts.
    var agent: CapabilityAgent?
}

/// A capability Mac's time zone: what the app reads as the system's zone, and the system's change notice on the Mac's own
/// centre when a test moves it, as macOS posts `NSSystemTimeZoneDidChange` when the person changes zone.
final class CapabilityMacZone: Sendable {
    /// The centre the app's time zone follower listens on.
    let center = NotificationCenter()
    /// The zone now.
    private let zone: Mutex<TimeZone>

    /// A Mac in `zone`.
    init(_ zone: TimeZone) {
        self.zone = Mutex(zone)
    }

    /// The zone now.
    var current: TimeZone {
        zone.withLock { $0 }
    }

    /// The Mac moved to `zone`: the system posts its change notice.
    func move(to zone: TimeZone) {
        self.zone.withLock { $0 = zone }
        center.post(name: .NSSystemTimeZoneDidChange, object: nil)
    }
}
