import FabricCore
import FabricJSON
import FabricTestHarness
import FabricTestScratch
import Foundation
import Synchronization

/// Real `FabricHost` processes on manual clocks against tuwunel (docs/TESTING.md 2 "Processes"; PN 4.4; ES 1.13.8):
/// the system suites' rig for what only a process boundary shows (kernel locks across processes, the account store's
/// one real kill, lifecycle signals, cross-process visibility, the launch environment). Everything else runs in
/// process on `HostRig`.
///
/// - The server is a `ServerFarm` tenant of the configuration the test asks for: a shared tuwunel, no slot to wait for.
/// - Each host gets a listener of its own on the tenant (`TestTenant.proxy`, virtual clock, virtual long polls) and
///   sends every request through it (`--homeserver`), so its exchanges are compared with the requests its own listener
///   holds parked, and a killed or stopped host's parked long polls end on their listener's clock without standing
///   between the others and their settle.
/// - Every host runs `--clock manual --signals relay` with the rig's shared epoch (`--clock-epoch`, the epoch plus the
///   rig's time at launch, so receipts compare as one machine's), and joins the rig's `Timeline`, which settles the
///   hosts with their listeners, carries their signals between the hosts of a root and moves every clock in one
///   deadline order. At most `maximumHosts` hosts.
/// - Teardown closes every host's lifeline together (a stopped one is let run first), closes the listeners and writes
///   the rig's launch-phase report (`ProcessRigReport`, never gating).
///
/// ```swift
/// try await ProcessRig.with { rig in
///     let agent = try await rig.launch(.agent)
///     let account = try await rig.signIn("alice", through: agent)
///     let first = try await agent.waitForOwning(account.key)
///     try await rig.settle()
///     try await rig.advance(by: .seconds(30))
/// }
/// ```
final class ProcessRig: Sendable {
    /// The most hosts one rig runs: the app, the agent and one host of another Mac at most.
    static let maximumHosts = 3
    /// The machine clock's reading at the rig's start, in time since boot, which every host's receipts are stamped from.
    static let epoch = Duration.seconds(86_400)

    /// The test's share of the server.
    let tenant: TestTenant
    /// The data root of every host but those of another Mac.
    let root: URL
    /// The shared notification-center journal of the root.
    let center: URL
    /// Where host logs and host temporary folders go.
    let folder: URL
    /// Which `FabricHost` executable the hosts run.
    let binary: HostBinary
    /// The one time of the hosts and their listeners.
    let timeline: Timeline
    /// The hosts launched so far, in launch order.
    private let hosts = Mutex<[ProcessRigHost]>([])

    /// Runs `body` on a rig over a tenant of `configuration`, whose hosts run `binary`, and tears the rig down whether
    /// `body` returned or threw; `test` names the tenant and the report.
    static func with<Result: Sendable>(
        configuration: ServerConfiguration = .standard, binary: HostBinary = .built, test: String = #function, file: String = #fileID,
        isolation: isolated (any Actor)? = #isolation, _ body: (ProcessRig) async throws -> Result
    ) async throws -> Result {
        let tenant = try await ServerFarm.shared.tenant(configuration, test: test, file: file)
        let rig = try await ProcessRig(tenant: tenant, binary: binary)
        let outcome: Swift.Result<Result, any Error>
        do {
            outcome = .success(try await body(rig))
        } catch {
            outcome = .failure(error)
        }
        await rig.tearDown(test: "\(file)/\(test)")
        return try outcome.get()
    }

    /// A rig over `tenant` with a fresh root.
    private init(tenant: TestTenant, binary: HostBinary) async throws {
        self.tenant = tenant
        self.binary = binary
        root = try TestScratch.newFolder(named: "root")
        center = root.appending(path: "notification-center.jsonl", directoryHint: .notDirectory)
        folder = try await HarnessPool.shared.allocateDirectory(suite: "process-rig")
        timeline = Timeline()
    }

    /// Starts a host of `role` on the rig's root, or on `mac`'s, with its own listener; returns it once it wrote
    /// `ready` and joined the timeline. `crashPoints` are armed in its environment and `arguments` added to its command
    /// line. A fourth host fails with `ProcessRigFailure.tooManyHosts`.
    func launch(
        _ role: HostRoleArgument, on mac: TestMac? = nil, crashPoints: [CrashPointRule] = [], arguments: [String] = []
    ) async throws -> ProcessRigHost {
        let index = hosts.withLock { $0.count }
        guard index < Self.maximumHosts else {
            throw ProcessRigFailure.tooManyHosts(Self.maximumHosts)
        }
        let listener = try await tenant.proxy(clock: .virtual)
        let epoch = Self.epoch + (await timeline.now)
        let hostRoot = mac?.root ?? root
        let watch = Stopwatch.start()
        let system: SystemHost
        do {
            system = try await SystemHost.launch(
                role: role, root: hostRoot, center: mac?.center ?? center, folder: folder, name: "fabric-host-\(index)-\(role.rawValue)",
                crashPoints: crashPoints,
                arguments: [
                    "--clock", "manual", "--clock-epoch", String(Self.nanoseconds(of: epoch)), "--signals", "relay", "--homeserver",
                    listener.url.absoluteString,
                ] + arguments, binary: binary)
        } catch {
            await listener.stop()
            throw error
        }
        let spawnToReady = watch.elapsed()
        let channel = ManualHostChannel(name: system.name, peer: system.channel, signalScope: hostRoot.standardizedFileURL.path(percentEncoded: false))
        let member = await timeline.join(channel, through: listener)
        let host = ProcessRigHost(system: system, listener: listener, member: member, spawnToReady: spawnToReady)
        hosts.withLock { $0.append(host) }
        return host
    }

    /// Another Mac: a data root of its own (registry, stores, keychain file, notification center) on the same server,
    /// whose hosts exchange no signals with the rig root's.
    func anotherMac(named name: String) throws -> TestMac {
        let root = try TestScratch.newFolder(named: name)
        return TestMac(root: root, center: root.appending(path: "notification-center.jsonl", directoryHint: .notDirectory))
    }

    /// Registers a user of the tenant and signs its device in as an account of `host`'s root through `host`, with
    /// `host`'s listener as the account's homeserver.
    func signIn(_ prefix: String, through host: ProcessRigHost) async throws -> SystemAccount {
        try await signIn(try await tenant.registerUser(prefix: prefix), through: host)
    }

    /// Signs `user`'s device in as an account of `host`'s root through `host`.
    func signIn(_ user: TestAccount, through host: ProcessRigHost) async throws -> SystemAccount {
        try await host.system.provision(user, homeserver: host.listener.url)
    }

    /// Returns once every running host and its listener are settled and no relayed signal waits (`Timeline.settle()`).
    func settle() async throws {
        try await timeline.settle()
    }

    /// Moves every running host's clocks and every listener's by `duration`, in deadline order (`Timeline.advance`).
    func advance(by duration: Duration) async throws {
        try await timeline.advance(by: duration)
    }

    /// Moves the hosts' continuous clocks and the listeners' by `duration`, as a sleeping Mac (`Timeline.sleepMachine`).
    func sleepMachine(for duration: Duration) async throws {
        try await timeline.sleepMachine(for: duration)
    }

    /// Stops `host` with `SIGSTOP`: the timeline leaves it out (its clocks stand still) until `resume(_:)`.
    func stop(_ host: ProcessRigHost) async throws {
        try await timeline.stopped(host.member)
        try await host.system.controller.stop()
    }

    /// Resumes `host` with `SIGCONT` and takes it back into the timeline; the next settle delivers the signals posted
    /// to it meanwhile.
    func resume(_ host: ProcessRigHost) async throws {
        try await host.system.controller.resume()
        try await timeline.resumed(host.member)
    }

    /// The hosts launched so far.
    var launched: [ProcessRigHost] {
        hosts.withLock { $0 }
    }

    /// Ends every host (lifelines closed together), closes the listeners and writes the report of `test`.
    private func tearDown(test: String) async {
        let hosts = launched
        await JSONLinePeer.stop(together: hosts.map(\.system.channel))
        for host in hosts {
            await host.listener.stop()
        }
        await ProcessRigReport.write(test: test, tenant: tenant.naming.tag, hosts: hosts, statistics: await timeline.statistics)
    }

    /// The whole nanoseconds of `duration`, saturating.
    private static func nanoseconds(of duration: Duration) -> Int64 {
        let parts = duration.components
        let seconds = parts.seconds.multipliedReportingOverflow(by: 1_000_000_000)
        guard !seconds.overflow else {
            return .max
        }
        let total = seconds.partialValue.addingReportingOverflow(parts.attoseconds / 1_000_000_000)
        return total.overflow ? .max : total.partialValue
    }
}

/// Why a `ProcessRig` refused a step.
enum ProcessRigFailure: Error, Equatable {
    /// The rig runs this many hosts already, its maximum.
    case tooManyHosts(Int)
}
