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
///   A configuration the farm refuses to share (`ConfigurationSharing.exclusive`, the large account's prebuilt
///   database) runs on a server the rig owns instead (`OwnedServerProcessRig`); every other part of the rig is the same.
/// - Each host gets a listener of its own in front of the server (`ProcessRigServer.hostListener()`, virtual clock,
///   virtual long polls) and sends every request through it (`--homeserver`), so its exchanges are compared with the
///   requests its own listener holds parked, and a killed or stopped host's parked long polls end on their listener's
///   clock without standing between the others and their settle.
/// - Every host runs `--clock manual --signals relay` with the rig's shared epoch (`--clock-epoch`, the epoch plus the
///   rig's time at launch, so receipts compare as one machine's), and joins the rig's `Timeline`, which settles the
///   hosts with their listeners, carries their signals between the hosts of a root and moves every clock in one
///   deadline order. At most `maximumHosts` hosts run at once; a host that quit or was killed is gone from that count.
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
typealias ProcessRig = ServedProcessRig<TestTenant>

/// A `ProcessRig` over the server `Server` names: a farm tenant (`ProcessRig`) or a server of the rig's own
/// (`OwnedServerProcessRig`). Generic so each kind keeps what only it has (a tenant's names and operator commands, an
/// owned server's prebuilt accounts) while hosts, listeners and the timeline are one implementation.
final class ServedProcessRig<Server: ProcessRigServer>: Sendable {
    /// The most hosts one rig runs at once: the app, the agent and one host of another Mac at most.
    static var maximumHosts: Int {
        3
    }

    /// The machine clock's reading at the rig's start, in time since boot, which every host's receipts are stamped from.
    static var epoch: Duration {
        .seconds(86_400)
    }

    /// The server every host's listener forwards to.
    let server: Server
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
    /// Whether the rig's hosts make their stores' syncs.
    let storeSyncs: RigStoreSyncs
    /// The hosts launched so far, in launch order.
    private let hosts = Mutex<[ProcessRigHost]>([])
    /// The servers beside `server` each host launched from now on also reaches, by server name (`addServer`).
    private let others = Mutex<[(name: String, server: any ProcessRigServer)]>([])

    /// Runs `body` on `rig` and tears the rig down whether `body` returned or threw; `test` and `file` name the report.
    static func run<Result: Sendable>(
        _ rig: ServedProcessRig, test: String, file: String, isolation: isolated (any Actor)? = #isolation,
        _ body: (ServedProcessRig) async throws -> Result
    ) async -> Swift.Result<Result, any Error> {
        let outcome: Swift.Result<Result, any Error>
        do {
            outcome = .success(try await body(rig))
        } catch {
            outcome = .failure(error)
        }
        await rig.tearDown(test: "\(file)/\(test)")
        return outcome
    }

    /// A rig over `server` with a fresh root, whose hosts make their stores' syncs as `storeSyncs` says.
    init(server: Server, binary: HostBinary, storeSyncs: RigStoreSyncs = .skippedUnlessKilled) async throws {
        self.server = server
        self.binary = binary
        self.storeSyncs = storeSyncs
        root = try TestScratch.newFolder(named: "root")
        center = root.appending(path: "notification-center.jsonl", directoryHint: .notDirectory)
        folder = try await HarnessPool.shared.allocateDirectory(suite: "process-rig")
        timeline = Timeline()
    }

    /// Starts a host of `role` on the rig's root, or on `mac`'s, with its own listener; returns it once it wrote
    /// `ready` and joined the timeline. `crashPoints` are armed in its environment and `arguments` added to its command
    /// line; the host skips its stores' syncs (`--store-syncs skipped`) unless the rig keeps them or `crashPoints` arm a
    /// kill, whose test is what survives it. A fourth host while three still run fails with
    /// `ProcessRigFailure.tooManyHosts`.
    func launch(
        _ role: HostRoleArgument, on mac: TestMac? = nil, crashPoints: [CrashPointRule] = [], arguments: [String] = []
    ) async throws -> ProcessRigHost {
        let index = hosts.withLock { $0.count }
        let running = hosts.withLock { launched in launched.filter { !$0.system.hasExited }.count }
        guard running < Self.maximumHosts else {
            throw ProcessRigFailure.tooManyHosts(Self.maximumHosts)
        }
        let listener = try await server.hostListener()
        var otherListeners: [FaultProxy] = []
        for other in others.withLock({ $0 }) {
            do {
                otherListeners.append(try await other.server.hostListener())
            } catch {
                await listener.stop()
                for opened in otherListeners {
                    await opened.stop()
                }
                throw error
            }
        }
        let servers = zip(others.withLock { $0.map(\.name) }, otherListeners).map { "\($0)=\($1.url.absoluteString)" }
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
                ] + (servers.isEmpty ? [] : ["--homeserver-of", servers.joined(separator: ",")])
                    + storeSyncs.arguments(crashPoints: crashPoints) + arguments, binary: binary)
        } catch {
            await listener.stop()
            for opened in otherListeners {
                await opened.stop()
            }
            throw error
        }
        let spawnToReady = watch.elapsed()
        let channel = ManualHostChannel(name: system.name, peer: system.channel, signalScope: hostRoot.standardizedFileURL.path(percentEncoded: false))
        let member = await timeline.join(channel, through: otherListeners.isEmpty ? listener as any TimelineListener : ListenerGroup([listener] + otherListeners))
        let host = ProcessRigHost(system: system, listener: listener, otherListeners: otherListeners, member: member, spawnToReady: spawnToReady)
        hosts.withLock { $0.append(host) }
        return host
    }

    /// Adds `server`, whose name is `name`, beside the rig's: every host launched from now on reaches it through a
    /// listener of its own in front of it (`ProcessRigHost.otherListeners`), which the timeline settles and moves with
    /// the host's main one, and sends there the requests of each account whose user ID names `name` (agent access 7.8's
    /// two servers). A host launched before keeps reaching only the rig's server.
    func addServer(named name: String, _ server: any ProcessRigServer) {
        others.withLock { $0.append((name, server)) }
    }

    /// Another Mac: a data root of its own (registry, stores, keychain file, notification center) on the same server,
    /// whose hosts exchange no signals with the rig root's.
    func anotherMac(named name: String) throws -> TestMac {
        let root = try TestScratch.newFolder(named: name)
        return TestMac(root: root, center: root.appending(path: "notification-center.jsonl", directoryHint: .notDirectory))
    }

    /// Registers a user of the server and signs its device in as an account of `host`'s root through `host`, with
    /// `host`'s listener as the account's homeserver.
    func signIn(_ prefix: String, through host: ProcessRigHost, sharingPolicy: String? = nil) async throws -> SystemAccount {
        try await signIn(try await server.registerUser(prefix: prefix), through: host, sharingPolicy: sharingPolicy)
    }

    /// Signs `user`'s device in as an account of `host`'s root through `host`, with the room-key sharing policy
    /// `sharingPolicy` names (`SystemHost.provision`).
    func signIn(_ user: TestAccount, through host: ProcessRigHost, sharingPolicy: String? = nil) async throws -> SystemAccount {
        try await host.system.provision(user, homeserver: host.listener.url, sharingPolicy: sharingPolicy)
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
            for other in host.otherListeners {
                await other.stop()
            }
        }
        await ProcessRigReport.write(test: test, tenant: server.reportName, hosts: hosts, statistics: await timeline.statistics)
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

extension ServedProcessRig where Server == TestTenant {
    /// The test's share of the server.
    var tenant: TestTenant {
        server
    }

    /// Runs `body` on a rig over a tenant of `configuration`, whose hosts run `binary`, and tears the rig down whether
    /// `body` returned or threw; `test` names the tenant and the report.
    static func with<Result: Sendable>(
        configuration: ServerConfiguration = .standard, binary: HostBinary = .built, storeSyncs: RigStoreSyncs = .skippedUnlessKilled,
        test: String = #function, file: String = #fileID, isolation: isolated (any Actor)? = #isolation, _ body: (ProcessRig) async throws -> Result
    ) async throws -> Result {
        let tenant = try await ServerFarm.shared.tenant(configuration, test: test, file: file)
        let rig = try await ProcessRig(server: tenant, binary: binary, storeSyncs: storeSyncs)
        return try await run(rig, test: test, file: file, body).get()
    }
}

/// The server behind a process rig's listeners: what the rig itself needs of it. A test reaches the server's other
/// faces through the rig's own kind (`ProcessRig.tenant`, `OwnedServerProcessRig.instance`).
protocol ProcessRigServer: Sendable {
    /// Opens the listener one host's requests go through: in front of the server, with delays and long polls on a
    /// virtual clock the rig's timeline moves.
    func hostListener() async throws -> FaultProxy

    /// Registers a new user at the server.
    func registerUser(prefix: String) async throws -> TestAccount

    /// The name of the rig's report file.
    var reportName: String { get }
}

extension TestTenant: ProcessRigServer {
    /// The tenant's own listener (`TestTenant.proxy`), which refuses other tenants' tokens.
    func hostListener() async throws -> FaultProxy {
        try await proxy(clock: .virtual)
    }

    /// The tenant's tag, which leads back to the test in a shared server's log too.
    nonisolated var reportName: String {
        naming.tag
    }
}

/// Why a `ProcessRig` refused a step.
enum ProcessRigFailure: Error, Equatable {
    /// The rig runs this many hosts already, its maximum.
    case tooManyHosts(Int)
    /// A server of the rig's own was asked for a configuration the farm shares: such a test takes a tenant
    /// (`ProcessRig`).
    case shareableConfiguration
}

/// Whether a process rig's hosts make their stores' syncs (`FabricHost --store-syncs`, `StoreSyncs`). A real
/// `F_FULLFSYNC` per commit in every host of the system suite queued behind every other process's flushes on the Mac,
/// while what a host shows does not depend on a flush: a killed process loses nothing the kernel holds, and power loss
/// is cut in process on the test VFS's sync ledger. The tests whose subject is what survives a kill or damage keep them.
enum RigStoreSyncs: Sendable, Equatable {
    /// Every host makes the syncs its files declare (`RealKillPerStoreSystemTests`, `CrashSafeFilesSystemTests`).
    case declared
    /// A host skips them unless it is launched with crash points, whose kill is its test.
    case skippedUnlessKilled

    /// The command-line arguments of a host launched with `crashPoints`.
    func arguments(crashPoints: [CrashPointRule]) -> [String] {
        switch self {
        case .declared: ["--store-syncs", "declared"]
        case .skippedUnlessKilled: crashPoints.isEmpty ? ["--store-syncs", "skipped"] : ["--store-syncs", "declared"]
        }
    }
}
