import FabricCore
import FabricJSON
import FabricTestHarness
import Foundation

/// One `FabricHost` process of a system test (backbone 1.5; PN 4.4), driven over its JSON-lines control channel with
/// the harness's `JSONLinePeer` and controlled as a process (kill, stop, resume) with `ProcessController`. It is a
/// `HostEndpoint`, so its waits (`waitForOwning` and the others) are the event-driven ones an in-process `RigHost`
/// has.
///
/// The host's standard input is its lifeline: a test process that dies closes it and the host quits. Events (ownership
/// transitions, health, receipts, activations) are buffered from launch, so a test reads them whenever it looks.
///
/// ```swift
/// let agent = try await scenario.launch(.agent)
/// let generation = try await agent.waitForOwning(account.key)
/// try await agent.kill()
/// ```
final class SystemHost: HostEndpoint {
    /// The role the host runs.
    let role: HostRoleArgument
    /// The process.
    let controller: ProcessController
    /// The control channel.
    let channel: JSONLinePeer

    /// Starts a host of `role` on `root`, with `arguments` added to its command line and `crashPoints` armed in its
    /// environment, logging into `folder`; `binary` says which executable runs. Returns once the host wrote `ready`.
    static func launch(
        role: HostRoleArgument, root: URL, center: URL, folder: URL, name: String, crashPoints: [CrashPointRule], arguments: [String],
        binary: HostBinary = .built
    ) async throws -> SystemHost {
        let host = try spawn(
            role: role, root: root, center: center, folder: folder, name: name, crashPoints: crashPoints, arguments: arguments, binary: binary)
        _ = try await host.channel.waitForEvent(named: "ready")
        return host
    }

    /// Starts a host as `launch` does and returns it at once, before it wrote `ready`: for a start the test expects the
    /// host to refuse, whose `failed` event and exit it then reads.
    static func spawn(
        role: HostRoleArgument, root: URL, center: URL, folder: URL, name: String, crashPoints: [CrashPointRule], arguments: [String],
        binary: HostBinary = .built
    ) throws -> SystemHost {
        let spec = ProcessSpec(
            name: name, executable: try binary.url(),
            arguments: [
                "--host-role=\(role.rawValue)", "--root", root.path(percentEncoded: false), "--notification-center", center.path(percentEncoded: false),
            ] + arguments,
            environment: try environment(role: role, folder: folder), logFile: folder.appending(path: "\(name).log", directoryHint: .notDirectory),
            input: .commands, output: .lines)
        let controller = try ProcessController.launch(spec, crashPoints: crashPoints)
        return SystemHost(role: role, controller: controller, channel: JSONLinePeer(process: controller.process))
    }

    /// What a host of `role` gets in its environment besides the test process's own: its temporary folder, and in the
    /// agent role the variables launchd starts the agent with (`AgentLaunchEnvironment`: the space-efficient
    /// allocator mode, PN 1.15), so a host standing in for the agent allocates as the agent does.
    static func environment(role: HostRoleArgument, folder: URL) throws(HarnessFailure) -> [String: String] {
        let own = ["TMPDIR": folder.path(percentEncoded: false)]
        switch role {
        case .app: return own
        case .agent: return try AgentLaunchEnvironment.variables().merging(own) { _, new in new }
        }
    }

    /// A handle over a started process.
    private init(role: HostRoleArgument, controller: ProcessController, channel: JSONLinePeer) {
        self.role = role
        self.controller = controller
        self.channel = channel
    }

    /// The host's pid.
    var pid: Int32 {
        controller.process.processIdentifier
    }

    /// Whether the process has ended.
    var hasExited: Bool {
        controller.process.exit != nil
    }

    /// The process's name.
    var name: String {
        controller.process.name
    }

    /// Sends a control line and returns its result.
    @discardableResult
    func command(_ command: String, _ arguments: JSONValue) async throws -> JSONView {
        try await channel.send(command, arguments)
    }

    /// Every event named `name` the host wrote so far.
    func events(named name: String) -> [PeerEvent] {
        channel.events(named: name)
    }

    /// The first event named `name` whose data satisfies `predicate`, waiting for it; a host whose output ends first
    /// (it exited) fails the wait with its exit and log tail.
    func next(event name: String, where predicate: (JSONView) -> Bool) async throws -> PeerEvent {
        try await channel.waitForEvent(named: name, where: predicate)
    }

    /// Signs `user` in as an account of the root through this host; returns the account. `sharingPolicy` names the
    /// account's room-key sharing policy (`default` for the app's own default); without it the host gives the account
    /// `crossSignedOrIdentityless`, which the suites' nio peers need, since they never cross-sign.
    func provision(_ user: TestAccount, homeserver: URL, sharingPolicy: String? = nil) async throws -> SystemAccount {
        var arguments: JSONObject = [
            "user": .string(user.userID.rawValue), "device": .string(user.deviceID.rawValue), "accessToken": .string(user.accessToken),
            "homeserver": .string(homeserver.absoluteString),
        ]
        if let sharingPolicy {
            arguments["sharingPolicy"] = .string(sharingPolicy)
        }
        let result = try await command("provision", .object(arguments))
        return SystemAccount(user: user, key: try result.decode(AccountKey.self, at: "account"))
    }

    /// Asks the host to quit and waits until it exited: there is no deadline, each exit follows from the quit alone
    /// (a host that never exits is a hang the runner's watchdog reports). It throws nothing itself; callers keep `try`
    /// for the hosts whose quit can fail.
    func quit() async throws {
        _ = try? await channel.send("quit", [:])
        _ = await controller.process.exited()
    }

    /// Waits for the host to die at an armed crash point: `true` when it did, `false` when it exited cleanly first (it
    /// wrote `exited` and ended with status 0, never reaching the point). A crash point ends the process with
    /// `SIGKILL`, but in a process with several threads the `_exit(EXIT_FAILURE)` that follows the self-signal can win
    /// the race (`CrashPoint.reach()`), so an exit with status 1 and no `exited` event counts as the crash too; any
    /// other end is a failure. The exit is recorded when the process ends, which can come before its last lines were
    /// read, so the `exited` event is waited for until it arrives or the output ends (which follows the exit). There is
    /// no deadline: a host that neither reaches its point nor ends is a hang, so a caller whose point cannot be reached
    /// ends the host itself (`quit()`) once it knows.
    func waitForCrashPoint() async throws -> Bool {
        let exit = await controller.process.exited()
        let wroteExited = (try? await channel.waitForEvent(named: "exited")) != nil
        switch exit {
        case .signaled(SIGKILL):
            return true
        case .exited(EXIT_FAILURE) where !wroteExited:
            return true
        case .exited(EXIT_SUCCESS) where wroteExited:
            return false
        case let other:
            throw HarnessFailure.processExited(name: controller.process.name, exit: other, logTail: controller.process.logTail(lines: 40))
        }
    }

    /// Ends the host with `SIGKILL`.
    func kill() async throws {
        await controller.kill()
    }
}

/// A send written to an inbox through a host.
struct SubmittedSend: Sendable, Equatable {
    /// The command's ID, 32 hex digits.
    let command: String
    /// The send's transaction ID.
    let transaction: String
}

/// The `--host-role` of a host.
enum HostRoleArgument: String, Sendable {
    /// The app role.
    case app
    /// The agent role.
    case agent
}

/// One account of a test root: the server's user and device, and the registry's key.
struct SystemAccount: Sendable {
    /// The user and device at tuwunel.
    let user: TestAccount
    /// The account key in the root.
    let key: AccountKey
}

/// One `ownership` event of a host.
struct OwnershipEvent: Sendable, Equatable {
    /// The account.
    let account: AccountKey
    /// `observing`, `acquiring`, `owning` or `yielding`.
    let state: String
    /// The generation of an owning state.
    let generation: Int64?
    /// The reason of an observing or yielding state.
    let reason: String?
    /// The host's clock at the event, in milliseconds since its start.
    let at: Int64

    /// The event of a peer event, `nil` when it is not one.
    init?(_ event: PeerEvent) {
        self.init(data: event.data)
    }

    /// The event of an `ownership` event's data, `nil` when it is not one.
    init?(data: JSONView) {
        guard let account = try? data.decode(AccountKey.self, at: "account"), let state = try? data.decode(String.self, at: "state"),
            let at = try? data.decode(Int64.self, at: "at")
        else {
            return nil
        }
        self.account = account
        self.state = state
        generation = try? data.decode(Int64.self, at: "generation")
        reason = try? data.decode(String.self, at: "reason")
        self.at = at
    }
}

/// One event's placements and decryption as a host's `events` probe reports them.
struct EventState: Sendable, Equatable {
    /// The event ID.
    let event: String
    /// How many main-sequence items hold it.
    let placements: Int64
    /// EI's decrypted body, `nil` when none is stored.
    let body: String?
    /// Why EI recorded the event undecryptable (`UndecryptableReason`'s case as the probe writes it), `nil` when it
    /// recorded no reason.
    var undecryptable: String? = nil
}

/// One event of a room's main sequence as a host's probe reports it.
struct TimelineEntry: Sendable, Equatable {
    /// The event ID.
    let event: String
    /// The envelope type.
    let type: String
    /// EI's decrypted body, `nil` when none is stored.
    let body: String?
}

/// Where the built `FabricHost` is: `FABRIC_HOST_BIN` (set by `scripts/test.sh` for every suite, by `report` to the
/// `FabricHost` of its release build), else the build products folder that holds this test bundle, where SwiftPM puts
/// every executable it built with the tests.
///
/// The bundle is found through `Bundle(for:)` on a class of this target, which names the image the class was loaded
/// from: under `swiftpm-testing-helper` the test bundle is not among `Bundle.allBundles`, so a test bundle launched
/// without `FABRIC_HOST_BIN` (a bare `swift test` or helper call) would otherwise find no host at all.
enum HostExecutable {
    /// The executable's URL in this process's environment.
    static func url() throws -> URL {
        try url(environment: ProcessInfo.processInfo.environment)
    }

    /// The executable's URL in `environment`: its `FABRIC_HOST_BIN`, else `FabricHost` beside the test bundle.
    static func url(environment: [String: String]) throws -> URL {
        if let path = environment["FABRIC_HOST_BIN"] {
            return URL(filePath: path, directoryHint: .notDirectory)
        }
        let candidate = Bundle(for: SystemHost.self).bundleURL.deletingLastPathComponent().appending(path: "FabricHost", directoryHint: .notDirectory)
        guard FileManager.default.isExecutableFile(atPath: candidate.path(percentEncoded: false)) else {
            throw HarnessFailure.toolMissing(name: "FabricHost", path: "FABRIC_HOST_BIN or \(candidate.path(percentEncoded: false))")
        }
        return candidate
    }
}
