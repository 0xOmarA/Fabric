import FabricCore
import FabricJSON
import FabricTestHarness
import Foundation

/// One `FabricHost` process of a system test (backbone 1.5; PN 4.4), driven over its JSON-lines control channel with
/// the harness's `JSONLinePeer` and controlled as a process (kill, stop, resume) with `ProcessController`.
///
/// The host's standard input is its lifeline: a test process that dies closes it and the host quits. Events (ownership
/// transitions, health, receipts, activations) are buffered from launch, so a test reads them whenever it looks.
///
/// ```swift
/// let agent = try await scenario.launch(.agent)
/// let generation = try await agent.waitForOwning(account.key)
/// try await agent.kill()
/// ```
final class SystemHost: Sendable {
    /// The role the host runs.
    let role: HostRoleArgument
    /// The process.
    let controller: ProcessController
    /// The control channel.
    let channel: JSONLinePeer

    /// Starts a host of `role` on `root`, with `arguments` added to its command line and `crashPoints` armed in its
    /// environment, logging into `folder`; `binary` says which executable runs.
    static func launch(
        role: HostRoleArgument, root: URL, center: URL, folder: URL, name: String, crashPoints: [CrashPointRule], arguments: [String],
        binary: HostBinary = .built
    ) async throws -> SystemHost {
        let spec = ProcessSpec(
            name: name, executable: try binary.url(),
            arguments: [
                "--host-role=\(role.rawValue)", "--root", root.path(percentEncoded: false), "--notification-center", center.path(percentEncoded: false),
            ] + arguments,
            environment: try environment(role: role, folder: folder), logFile: folder.appending(path: "\(name).log", directoryHint: .notDirectory),
            input: .commands, output: .lines)
        let controller = try ProcessController.launch(spec, crashPoints: crashPoints)
        let host = SystemHost(role: role, controller: controller, channel: JSONLinePeer(process: controller.process))
        _ = try await host.channel.waitForEvent(named: "ready")
        return host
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

    /// Sends a control line and returns its result.
    @discardableResult
    func command(_ name: String, _ arguments: JSONValue = [:]) async throws -> JSONView {
        try await channel.send(name, arguments)
    }

    /// Signs `user` in as an account of the root through this host; returns the account.
    func provision(_ user: TestAccount, homeserver: URL) async throws -> SystemAccount {
        let result = try await command(
            "provision",
            [
                "user": .string(user.userID.rawValue), "device": .string(user.deviceID.rawValue), "accessToken": .string(user.accessToken),
                "homeserver": .string(homeserver.absoluteString),
            ])
        return SystemAccount(user: user, key: try result.decode(AccountKey.self, at: "account"))
    }

    /// Every ownership event of `account` so far, oldest first.
    func ownership(of account: AccountKey) -> [OwnershipEvent] {
        channel.events(named: "ownership").compactMap { OwnershipEvent($0) }.filter { $0.account == account }
    }

    /// Waits until the host owns `account` with a generation above `previous` (any generation when `nil`); returns it.
    @discardableResult
    func waitForOwning(_ account: AccountKey, after previous: Int64? = nil, timeout: Duration = .seconds(60)) async throws -> Int64 {
        try await eventuallyFinds("\(controller.process.name) owns the account", timeout: timeout, interval: .milliseconds(20)) {
            if let exit = controller.process.exit {
                throw HarnessFailure.processExited(name: controller.process.name, exit: exit, logTail: controller.process.logTail(lines: 80))
            }
            return ownership(of: account).compactMap(\.generation).last { generation in previous.map { generation > $0 } ?? true }
        }
    }

    /// Waits for an ownership event of `account` in `state` after the first `skipping` events; returns it.
    @discardableResult
    func waitForState(_ state: String, of account: AccountKey, skipping: Int = 0, timeout: Duration = .seconds(60)) async throws -> OwnershipEvent {
        try await eventuallyFinds("\(controller.process.name) reaches \(state)", timeout: timeout, interval: .milliseconds(20)) {
            ownership(of: account).dropFirst(skipping).first { $0.state == state }
        }
    }

    /// Waits for an ownership event of `account` in `observing` whose blocking reason names `block` (an
    /// `OwnershipBlock` case, such as `custody`); returns it. Until the block's cause changes the host does not try to
    /// acquire again, so the account stays unowned by this host from that event on.
    @discardableResult
    func waitForBlocked(_ account: AccountKey, by block: String, timeout: Duration = .seconds(60)) async throws -> OwnershipEvent {
        try await eventuallyFinds("\(controller.process.name) is blocked by \(block)", timeout: timeout, interval: .milliseconds(20)) {
            ownership(of: account).first { $0.state == "observing" && ($0.reason?.contains("blocked(") ?? false) && ($0.reason?.contains(block) ?? false) }
        }
    }

    /// Waits until the host's lease of `account` ended: an `observing` event after its first `owning` one (the
    /// `yielding` state comes before it, published as the run sees the request, while the lease still holds the
    /// writer; the release shows as the next observing state); returns that event.
    @discardableResult
    func waitForLeaseEnd(of account: AccountKey, timeout: Duration = .seconds(60)) async throws -> OwnershipEvent {
        try await eventuallyFinds("\(controller.process.name) ends its lease", timeout: timeout, interval: .milliseconds(20)) {
            ownership(of: account).drop { $0.state != "owning" }.first { $0.state == "observing" }
        }
    }

    /// Milliseconds on the host's own clock from its `ready` event (the runtime starts right after) to its first
    /// owning of `account`: how long its acquisition took, yield included.
    func acquisitionTime(of account: AccountKey) throws -> Duration {
        guard let ready = channel.events(named: "ready").first.flatMap({ try? $0.data.decode(Int64.self, at: "at") }),
            let owning = ownership(of: account).first(where: { $0.state == "owning" })
        else {
            throw HarnessFailure.malformed(what: "\(controller.process.name) events", reason: "no ready or owning event")
        }
        return .milliseconds(owning.at - ready)
    }

    /// Asks the host to quit and waits until it exited.
    func quit(timeout: Duration = .seconds(60)) async throws {
        _ = try? await channel.send("quit", [:])
        let process = controller.process
        guard (try? await withinDeadline("\(process.name) to quit", timeout: timeout) { await process.exited() }) != nil else {
            throw HarnessFailure.timedOut(what: "\(controller.process.name) to quit")
        }
    }

    /// Waits up to `timeout` for the host to die at an armed crash point; `false` (after quitting it) when it is still
    /// running then. A crash point ends the process with `SIGKILL`, but in a process with several threads the
    /// `_exit(EXIT_FAILURE)` that follows the self-signal can win the race (`CrashPoint.reach()`), so an exit with status
    /// 1 and no `exited` event counts as the crash too; any other end is a failure.
    func waitForCrashPoint(timeout: Duration = .seconds(60)) async throws -> Bool {
        let process = controller.process
        switch try? await withinDeadline("\(process.name) to reach its crash point", timeout: timeout, { await process.exited() }) {
        case .none:
            try await quit()
            return false
        case .signaled(SIGKILL):
            return true
        case .exited(EXIT_FAILURE) where channel.events(named: "exited").isEmpty:
            return true
        case .some(let other):
            throw HarnessFailure.processExited(name: controller.process.name, exit: other, logTail: controller.process.logTail(lines: 40))
        }
    }

    /// Ends the host with `SIGKILL`.
    func kill() async throws {
        await controller.kill()
    }

    /// Ends the host however it is doing: closes its lifeline, then kills what is left.
    func stop() async {
        await channel.stop()
    }

    /// The answer of a store probe of `account`.
    func probe(_ probe: String, account: AccountKey, room: RoomId? = nil) async throws -> JSONView {
        var arguments: [JSONObject.Member] = [
            JSONObject.Member(key: "account", value: .string(account.rawValue)), JSONObject.Member(key: "probe", value: .string(probe)),
        ]
        if let room {
            arguments.append(JSONObject.Member(key: "room", value: .string(room.rawValue)))
        }
        return try await command("probe", .object(JSONObject(members: arguments)))
    }

    /// The main sequence of `room` in `account`'s store.
    func timeline(of room: RoomId, account: AccountKey) async throws -> [TimelineEntry] {
        try await probe("timeline", account: account, room: room).member("events").elements().map { element in
            TimelineEntry(
                event: try element.decode(String.self, at: "event"), type: try element.decode(String.self, at: "type"),
                body: try? element.decode(String.self, at: "body"))
        }
    }

    /// The placements and decrypted bodies of `events` in `account`'s store, read without the rest of their rooms.
    func eventStates(_ events: [EventId], account: AccountKey) async throws -> [EventState] {
        try await command("probe", ["account": .string(account.rawValue), "probe": "events", "events": .array(events.map { .string($0.rawValue) })])
            .member("events").elements().map { element in
                EventState(
                    event: try element.decode(String.self, at: "event"), placements: try element.decode(Int64.self, at: "placements"),
                    body: try? element.decode(String.self, at: "body"))
            }
    }

    /// The stored `next_batch` of `account`, `nil` before the first committed batch.
    func syncToken(of account: AccountKey) async throws -> String? {
        try? await probe("position", account: account).decode(String.self, at: "token")
    }

    /// Writes a text message to `room` into `account`'s inbox; returns its transaction ID.
    @discardableResult
    func submitText(_ body: String, to room: RoomId, account: AccountKey, transaction: String? = nil) async throws -> String {
        try await submitSend(body, to: room, account: account, transaction: transaction).transaction
    }

    /// Writes a text message to `room` into `account`'s inbox, under `commandKind` when given (the payload stays a
    /// `sync.sendRoomEvent` command's); returns the command and its transaction ID.
    func submitSend(_ body: String, to room: RoomId, account: AccountKey, transaction: String? = nil, commandKind: String? = nil)
        async throws -> SubmittedSend
    {
        var send: [JSONObject.Member] = [
            JSONObject.Member(key: "room", value: .string(room.rawValue)), JSONObject.Member(key: "body", value: .string(body)),
        ]
        if let transaction {
            send.append(JSONObject.Member(key: "transaction", value: .string(transaction)))
        }
        if let commandKind {
            send.append(JSONObject.Member(key: "commandKind", value: .string(commandKind)))
        }
        let result = try await command("submit", ["account": .string(account.rawValue), "send": .object(JSONObject(members: send))])
        return SubmittedSend(command: try result.decode(String.self, at: "command"), transaction: try result.decode(String.self, at: "transaction"))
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
        guard let account = try? event.data.decode(AccountKey.self, at: "account"), let state = try? event.data.decode(String.self, at: "state"),
            let at = try? event.data.decode(Int64.self, at: "at")
        else {
            return nil
        }
        self.account = account
        self.state = state
        generation = try? event.data.decode(Int64.self, at: "generation")
        reason = try? event.data.decode(String.self, at: "reason")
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

/// Where the built `FabricHost` is: `FABRIC_HOST_BIN` (set by `scripts/test.sh` for every suite but `bench`), else the
/// build products folder that holds this test bundle, where SwiftPM puts every executable it built with the tests.
///
/// The bundle is found through `Bundle(for:)` on a class of this target, which names the image the class was loaded
/// from: under `swiftpm-testing-helper` the test bundle is not among `Bundle.allBundles`, so the release Budget build
/// that `scripts/test.sh bench` runs without `FABRIC_HOST_BIN` would otherwise find no host at all.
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
