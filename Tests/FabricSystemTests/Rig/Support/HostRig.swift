import FabricCore
@testable import FabricHostKit
import FabricJSON
import FabricNet
import FabricRuntime
import FabricStore
import FabricTestDoubles
import FabricTestScratch
import FabricTestServer
import FabricTestTime
import Foundation

/// Several hosts on one root in the test process (docs/TESTING.md 2 "Processes"; PN 4.4; BB CR-W13-97): the system
/// suites' in-process rig, for every property that does not need a real process boundary.
///
/// - The server is a `MemoryHomeserver` on a manual clock of its own (`serverTime`) with the stateful routes of
///   `ServerModel` (accounts, rooms, sends, to-device, keys), and the counterparts are `InProcessPeer`s on it. A rig never
///   starts tuwunel or a proxy and opens no socket: every member sends through the one `RigWire`, so every request is a
///   tracked wait of the member that sent it.
/// - Members (`launch(.app)`, `launch(.agent)`) are production hosts (`HostMember`) on the rig's platform: a stand-in
///   pid and instance each, the rig's signal bus (`signals`), the rig's holder probe for the app (`RigHolderProbe`), their
///   own manual clocks (`--clock manual`) and their own crash scope bound to the rig root. They share the root's files
///   (`registry.sqlite`, the account stores, the keychain file, the notification center), as processes do, and their
///   role locks exclude each other as processes' do.
/// - `time` (`RigTime`) moves the members' clocks and the server's as one timeline (`advance(by:)`, `sleepMachine(for:)`,
///   `advance(member:by:)`, `settle()`) and fails the rig on work after a settle and before the next stimulus; a member
///   launched later starts its clocks at the rig machine's elapsed time.
/// - The rig's teardown concludes the self-check, abandons every member still running (`RigHost.abandon()`), so none
///   is left behind, then shuts the server down.
///
/// ```swift
/// try await HostRig.with(named: "handover") { rig in
///     let agent = try await rig.launch(.agent)
///     let account = try await rig.signIn("alice", through: agent)
///     let first = try await agent.waitForOwning(account.key)
///     let app = try await rig.launch(.app)
///     #expect(try await app.waitForOwning(account.key, after: first) == first + 1)
/// }
/// ```
final class HostRig: Sendable {
    /// The homeserver's host name: every member's `--homeserver` and every account point here.
    static let homeserverHost = "hs.fabric.test"
    /// The homeserver's URL.
    static let homeserver = "https://hs.fabric.test"
    /// The server name of the model's users (`@alice:fabric.test`).
    static let serverName = "fabric.test"
    /// The boot session every member reports, so the custody check and the identity gate read one machine.
    static let bootSession = "0123456789abcdef0123456789abcdef"

    /// The data root every member shares.
    let root: URL
    /// The server's clock.
    let serverTime: ManualTimeSource
    /// The server.
    let server: MemoryHomeserver
    /// The server's stateful routes.
    let model: ServerModel
    /// The members' signals.
    let signals: RigSignalBus
    /// The members' one transport.
    let wire: RigWire
    /// The members by pid.
    let directory: RigDirectory
    /// The rig's time: the members' clocks and the server's as one timeline, and the self-check of its settles.
    let time: RigTime

    /// A rig on a fresh scratch folder named `name` (the calling test's suite must have `.scratchDirectory`), whose
    /// server gives at most the last `timelineLimit` events of a room in one `/sync` (`ServerModel`'s default 10).
    init(named name: String, timelineLimit: Int = 10) throws {
        root = try TestScratch.newFolder(named: name)
        serverTime = ManualTimeSource()
        server = MemoryHomeserver(time: serverTime)
        model = ServerModel(server: server, serverName: Self.serverName, timelineLimit: timelineLimit)
        directory = RigDirectory()
        time = RigTime(server: server, directory: directory)
        signals = RigSignalBus(timeline: time)
        wire = RigWire(servers: [Self.homeserverHost: server], timeline: time)
    }

    /// Runs `body` on a fresh rig named `name` (its server's `/sync` timelines `timelineLimit` events long at most),
    /// then tears the rig down (every running member abandoned, the server shut down) whether `body` returned or threw;
    /// a failed teardown fails a body that passed.
    static func with<Result: Sendable>(
        named name: String, timelineLimit: Int = 10, isolation: isolated (any Actor)? = #isolation, _ body: (HostRig) async throws -> Result
    ) async throws -> Result {
        let rig = try HostRig(named: name, timelineLimit: timelineLimit)
        let outcome: Swift.Result<Result, any Error>
        do {
            outcome = .success(try await body(rig))
        } catch {
            outcome = .failure(error)
        }
        let teardown = await rig.tearDown()
        let result = try outcome.get()
        if let teardown {
            throw teardown
        }
        return result
    }

    /// Launches a member in `role` with `arguments` added to its command line (`--ignore-yields true`, `--runtime held`);
    /// returns it once it wrote `ready`. A member refused its role lock (another member of the role runs) fails with
    /// `RigFailure.launchFailed` naming `roleLockHeld`, as a second process of the role exits. Its clocks start at the
    /// rig machine's elapsed time (`RigTime.launchArguments`) and move with the rig's from then on.
    func launch(_ role: HostRole, _ arguments: [String] = []) async throws -> RigHost {
        try await launch(role, arguments, through: { $0 })
    }

    /// `launch(_:_:)` with the member's transport made by `transport` over its own wire to the rig: a fixture that
    /// stands between a member and the server (a wait the rig does not track, for the self-check's own tests).
    func launch(
        _ role: HostRole, _ arguments: [String], through transport: @escaping @Sendable (RigMemberWire) -> any HTTPTransport
    ) async throws -> RigHost {
        time.stimulus()
        let number = directory.nextMember()
        let identity = ProcessIdentity(pid: number.pid, instance: .drawn())
        let name = "\(role.name)-\(number.number)"
        let options = try HostOptions.parse(
            [
                "--root", root.path(percentEncoded: false), "--homeserver", Self.homeserver, "--host-role", role.name, "--clock", "manual",
                "--boot-session", Self.bootSession,
            ] + (arguments.contains("--clock-epoch") ? [] : time.launchArguments) + arguments)
        let lines = MemberLines(name: name)
        let output = HostOutput(sink: lines)
        let port = signals.port(for: identity.pid, yieldRequests: options.yieldRequests)
        let probe: any HolderProbe =
            switch role {
            case .app: RigHolderProbe(directory: directory, output: output)
            case .agent: NoHolderProbe()
            }
        let platform = HostPlatform(process: identity, signals: port, probe: probe, lifeline: .inProcess)
        let scope = CrashScope(world: root)
        let wire = wire
        let member: HostMember
        do throws(HostStartFailure) {
            member = try await CrashPoints.withScope(scope) { () async throws(HostStartFailure) -> HostMember in
                try await HostMember.start(
                    options, platform: platform, output: output, wire: { census in transport(RigMemberWire(wire: wire, member: name, census: census)) })
            }
        } catch {
            signals.remove(identity.pid)
            scope.abandon()
            throw RigFailure.launchFailed(role: role.name, reason: String(describing: error))
        }
        guard case .manual(let memberTime, _) = member.environment.time else {
            throw RigFailure.systemClocks(member: name)
        }
        let host = RigHost(
            name: name, role: role, identity: identity, member: member, lines: lines, time: memberTime, scope: scope, bus: signals, timeline: time,
            wire: wire)
        directory.add(host)
        host.start()
        return host
    }

    /// Registers the user `localpart` at the server and signs it in as an account of the root through `host`
    /// (`provision`); returns the account.
    func signIn(_ localpart: String, through host: RigHost) async throws -> RigAccount {
        let user = try model.registerUser(localpart)
        let result = try await host.command(
            "provision",
            [
                "user": .string(user.userId.rawValue), "device": .string(user.deviceId.rawValue),
                "accessToken": .string(user.accessToken.revealForAuthorizationHeader()), "homeserver": .string(Self.homeserver),
            ])
        return RigAccount(user: user, key: try result.decode(AccountKey.self, at: "account"))
    }

    /// Every member launched so far, in launch order.
    var members: [RigHost] {
        directory.members
    }

    /// Concludes the self-check of the last settle (`RigTime.conclude()`), severs every member still running, shuts the
    /// server down (every parked request fails, so no member waits on it), brings every member's run to its end,
    /// outside waits included, and forgets the members; the first failure, if any, the self-check's first. Every member
    /// dies before any run is ended, so no run's end waits on a lock another member still holds (an agent standing by on
    /// the app's `app.lock`).
    private func tearDown() async -> (any Error)? {
        var failure: (any Error)? = time.conclude()
        let members = directory.members
        for member in members where member.ending == nil {
            member.sever()
        }
        server.shutDown()
        for member in members where !member.hasRunEnded {
            do {
                try await member.bringToEnd(.await)
            } catch {
                failure = failure ?? error
            }
        }
        directory.clear()
        return failure
    }
}

/// One account of a rig root: the server's user and device, and the registry's key.
struct RigAccount: Sendable {
    /// The user and device at the server.
    let user: ModelAccount
    /// The account key in the root.
    let key: AccountKey
}
