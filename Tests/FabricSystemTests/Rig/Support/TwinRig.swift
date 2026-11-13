import FabricAPI
import FabricCore
@testable import FabricHostKit
import FabricJSON
import FabricStore
import FabricTestHarness
import FabricTestServer
import FabricTestTime
import Foundation

/// One scenario, two rigs (docs/TESTING.md 2 "Processes"): what a twin test writes its steps against, so the same steps
/// run on `HostRig` (members in the test process) and on `ProcessRig` (`FabricHost` processes against tuwunel), and the
/// test compares what each observed. A twin is the proof that the in-process rig's stand-ins for the operating system
/// (`RigSignalBus` for the signals between hosts, `RigHolderProbe` for the process table, `RigHost.pause()` and
/// `resume()` for `SIGSTOP` and `SIGCONT`, `RigHost.signalTerminate()` for `SIGTERM`, `RigHost.quit()` for the end of
/// standard input, stand-in pids, `MemoryHomeserver` for tuwunel) give the result the real mechanisms give.
///
/// Every step is one of the rigs' own: a twin adds no wait of its own, and every wait stays event-driven.
///
/// ```swift
/// let inProcess = try await HostRig.with(named: "twin") { try await Scenario.run(on: InProcessTwin(rig: $0)) }
/// let processes = try await ProcessRig.with { try await Scenario.run(on: ProcessTwin(rig: $0)) }
/// #expect(inProcess == processes)
/// ```
protocol TwinRig: Sendable {
    /// A host of the rig.
    associatedtype Host: HostEndpoint
    /// A user of the rig's server.
    associatedtype User: Sendable

    /// Which rig this is, for failure messages.
    var kind: TwinKind { get }

    /// Registers a new user at the rig's server, named after `prefix`.
    func user(_ prefix: String) async throws -> User

    /// A room `creator` creates with every member of `members` invited, each of whom then joins it at the server.
    func room(createdBy creator: User, joining members: [User]) async throws -> RoomId

    /// Starts a host of `role` with `arguments` added to its command line; returns once it is ready.
    func launch(_ role: TwinRole, arguments: [String]) async throws -> Host

    /// Signs `user` in as an account of the root through `host`; returns the account's key.
    func signIn(_ user: User, through host: Host) async throws -> AccountKey

    /// Returns once every running host and the server are settled.
    func settle() async throws

    /// Moves every running host's clocks and the server's by `duration`, in deadline order, settling at each wake.
    func advance(by duration: Duration) async throws

    /// Moves only the continuous clocks by `duration`, as a sleeping Mac.
    func sleepMachine(for duration: Duration) async throws

    /// Moves the clocks by `duration` across a step in which an account changes hands to `successor` (an escalation's
    /// `SIGTERM` ends the owner); the caller waits for the successor's `owning` event, then settles. `ProcessRig` moves
    /// every clock, as `advance(by:)`. `HostRig` moves the successor's clocks alone, with no settle of the whole rig:
    /// the successor waits for `owner.lock` in a blocking `flock` that the old owner's release ends, and a settle that
    /// ran while the lock changed hands could end before that wait does and find the successor's work after it.
    func advanceAcrossHandover(by duration: Duration, to successor: Host) async throws

    /// Starts a host of `role` that takes an account over from its running owner, which asks it to yield; the caller
    /// waits for its `owning` event, then settles. `ProcessRig` settles after the launch, since its timeline carries
    /// the yield request at a settle; `HostRig` does not settle while the lock changes hands
    /// (`advanceAcrossHandover(by:to:)`), and its bus carries the request at once.
    func launchTakingOver(_ role: TwinRole) async throws -> Host

    /// Stops `host`, which owns `account` and has settled, as `SIGSTOP` does.
    func stop(_ host: Host, owning account: AccountKey) async throws

    /// Resumes a stopped `host`, as `SIGCONT` does: the signals held for it reach it, and if one asks it to yield, the
    /// account changes hands; the caller waits for the successor's `owning` event, then settles. `ProcessRig` settles
    /// after `SIGCONT`, since its timeline delivers held signals at a settle; `HostRig` delivers them at once and does
    /// not settle while the lock changes hands.
    func resume(_ host: Host) async throws

    /// The pid `host` writes into lock holder records and the app's probe asks about.
    func pid(of host: Host) -> Int32

    /// Asks `host` to quit, as the end of its standard input does, and returns once it ended.
    func quit(_ host: Host) async throws

    /// How `host` has ended so far: `nil` while it runs.
    func end(of host: Host) -> TwinEnd?

    /// Waits until `host` ended and returns how.
    func awaitEnd(of host: Host) async -> TwinEnd

    /// Posts a text message with `body` to `room` as `sender`, and returns once `owner`, the account's owner, has the
    /// answer of its long poll that carries it and the rig settled.
    func deliver(_ body: String, to room: RoomId, as sender: User, owner: Host) async throws -> EventId

    /// Posts a text message with `body` to `room` as `sender` and settles the rig, whether or not a host reads it: a
    /// stopped owner's long poll is answered and the answer waits for it.
    func post(_ body: String, to room: RoomId, as sender: User) async throws -> EventId
}

/// The rig a twin step ran on.
enum TwinKind: String, Sendable, CaseIterable {
    /// `HostRig`: members in the test process.
    case inProcess
    /// `ProcessRig`: `FabricHost` processes against tuwunel.
    case processes
}

/// The role of a twin's host.
enum TwinRole: Sendable {
    /// The headless role.
    case agent
    /// The UI role.
    case app
}

/// How a host ended, in the terms both rigs share.
enum TwinEnd: Sendable, Equatable {
    /// It quit cleanly: a process that exited with status 0, a member whose run returned after its quit.
    case quitCleanly
    /// Anything else: the description of the process's exit or the member's end.
    case other(String)
}

/// `HostRig` as a twin's rig.
struct InProcessTwin: TwinRig {
    /// The rig.
    let rig: HostRig

    /// `HostRig`.
    var kind: TwinKind {
        .inProcess
    }

    /// A user of the rig's `ServerModel`, `<prefix>` as its localpart.
    func user(_ prefix: String) async throws -> ModelAccount {
        try rig.model.registerUser(prefix)
    }

    /// `createRoom` as `creator`, then `join` as each member: one request each at the in-process server.
    func room(createdBy creator: ModelAccount, joining members: [ModelAccount]) async throws -> RoomId {
        let created = try await RigClient(server: rig.server, account: creator).call(
            .post, "createRoom", body: ["name": "Rig room", "invite": .array(members.map { .string($0.userId.rawValue) })])
        guard let text = created?.field("room_id")?.textValue else {
            throw HarnessFailure.malformed(what: "the in-process server's createRoom answer", reason: "no room_id")
        }
        let room = try RoomId(text)
        for member in members {
            try await RigClient(server: rig.server, account: member).call(.post, "join/\(RigPath.segment(room.rawValue))", body: [:])
        }
        return room
    }

    /// `HostRig.launch(_:_:)`.
    func launch(_ role: TwinRole, arguments: [String]) async throws -> RigHost {
        switch role {
        case .agent: try await rig.launch(.agent, arguments)
        case .app: try await rig.launch(.app, arguments)
        }
    }

    /// `provision` through `host`.
    func signIn(_ user: ModelAccount, through host: RigHost) async throws -> AccountKey {
        try await rig.signIn(user, through: host).key
    }

    /// `RigTime.settle()`.
    func settle() async throws {
        try await rig.time.settle()
    }

    /// `RigTime.advance(by:)`.
    func advance(by duration: Duration) async throws {
        try await rig.time.advance(by: duration)
    }

    /// `RigTime.sleepMachine(for:)`.
    func sleepMachine(for duration: Duration) async throws {
        try await rig.time.sleepMachine(for: duration)
    }

    /// The successor's clocks alone, after it settled, declared as a stimulus of the rig.
    func advanceAcrossHandover(by duration: Duration, to successor: RigHost) async throws {
        try await successor.settle()
        rig.time.stimulus()
        await successor.time.advance(by: duration)
    }

    /// `HostRig.launch(_:_:)`, with no settle.
    func launchTakingOver(_ role: TwinRole) async throws -> RigHost {
        try await launch(role, arguments: [])
    }

    /// `RigHost.pause()`: the rig's `SIGSTOP`, of a member that has settled.
    func stop(_ host: RigHost, owning account: AccountKey) async throws {
        try await host.settle()
        try host.pause()
    }

    /// `RigHost.resume()`, with no settle.
    func resume(_ host: RigHost) async throws {
        try await host.resume()
    }

    /// The member's stand-in pid.
    func pid(of host: RigHost) -> Int32 {
        host.identity.pid
    }

    /// `RigHost.quit()`.
    func quit(_ host: RigHost) async throws {
        try await host.quit()
    }

    /// The member's end, `nil` while its run has not returned.
    func end(of host: RigHost) -> TwinEnd? {
        host.ending.map(Self.twinEnd)
    }

    /// `RigHost.runEnd()`.
    func awaitEnd(of host: RigHost) async -> TwinEnd {
        Self.twinEnd(await host.runEnd())
    }

    /// The post at the in-process server, then a settle: the owner's long poll is answered at the post and the settle
    /// waits until it applied the answer.
    func deliver(_ body: String, to room: RoomId, as sender: ModelAccount, owner: RigHost) async throws -> EventId {
        try await post(body, to: room, as: sender)
    }

    /// The post at the in-process server, then a settle; a paused member's answer waits in its answer hold.
    func post(_ body: String, to room: RoomId, as sender: ModelAccount) async throws -> EventId {
        let transaction = body.replacingOccurrences(of: " ", with: "-")
        let sent = try await RigClient(server: rig.server, account: sender).call(
            .put, "rooms/\(RigPath.segment(room.rawValue))/send/m.room.message/\(RigPath.segment(transaction))",
            body: ["msgtype": "m.text", "body": .string(body)])
        guard let text = sent?.field("event_id")?.textValue else {
            throw HarnessFailure.malformed(what: "the in-process server's send answer", reason: "no event_id")
        }
        try await rig.time.settle()
        return try EventId(text)
    }

    /// A member's end in a twin's terms.
    private static func twinEnd(_ end: MemberEnd) -> TwinEnd {
        switch end {
        case .quit: .quitCleanly
        case .bounded, .abandoned: .other(String(describing: end))
        }
    }
}

/// `ProcessRig` as a twin's rig.
struct ProcessTwin: TwinRig {
    /// The rig.
    let rig: ProcessRig

    /// `ProcessRig`.
    var kind: TwinKind {
        .processes
    }

    /// A user of the rig's tenant.
    func user(_ prefix: String) async throws -> TestAccount {
        try await rig.tenant.registerUser(prefix: prefix)
    }

    /// `ProcessRig.room(createdBy:joining:)`.
    func room(createdBy creator: TestAccount, joining members: [TestAccount]) async throws -> RoomId {
        try await rig.room(createdBy: creator, joining: members)
    }

    /// `ProcessRig.launch(_:arguments:)`.
    func launch(_ role: TwinRole, arguments: [String]) async throws -> ProcessRigHost {
        switch role {
        case .agent: try await rig.launch(.agent, arguments: arguments)
        case .app: try await rig.launch(.app, arguments: arguments)
        }
    }

    /// `ProcessRig.signIn(_:through:)`.
    func signIn(_ user: TestAccount, through host: ProcessRigHost) async throws -> AccountKey {
        try await rig.signIn(user, through: host).key
    }

    /// `ProcessRig.settle()`.
    func settle() async throws {
        try await rig.settle()
    }

    /// `ProcessRig.advance(by:)`.
    func advance(by duration: Duration) async throws {
        try await rig.advance(by: duration)
    }

    /// `ProcessRig.sleepMachine(for:)`.
    func sleepMachine(for duration: Duration) async throws {
        try await rig.sleepMachine(for: duration)
    }

    /// `ProcessRig.advance(by:)`.
    func advanceAcrossHandover(by duration: Duration, to successor: ProcessRigHost) async throws {
        try await rig.advance(by: duration)
    }

    /// `ProcessRig.launch(_:arguments:)`, then a settle.
    func launchTakingOver(_ role: TwinRole) async throws -> ProcessRigHost {
        let host = try await launch(role, arguments: [])
        try await rig.settle()
        return host
    }

    /// `SIGSTOP` at a moment the host holds none of the locks the account's next owner needs (`QuietStop`).
    func stop(_ host: ProcessRigHost, owning account: AccountKey) async throws {
        try await rig.stop(host, holdingNone: QuietStop.locks(of: account, root: rig.root))
    }

    /// `ProcessRig.resume(_:)` (`SIGCONT`), then a settle, which delivers the signals held for the host.
    func resume(_ host: ProcessRigHost) async throws {
        try await rig.resume(host)
        try await rig.settle()
    }

    /// The process's pid.
    func pid(of host: ProcessRigHost) -> Int32 {
        host.pid
    }

    /// The `quit` line, then the process's exit.
    func quit(_ host: ProcessRigHost) async throws {
        try await host.quit()
    }

    /// The process's exit, `nil` while it runs.
    func end(of host: ProcessRigHost) -> TwinEnd? {
        host.system.controller.process.exit.map(Self.twinEnd)
    }

    /// Waits for the process's exit.
    func awaitEnd(of host: ProcessRigHost) async -> TwinEnd {
        Self.twinEnd(await host.system.controller.process.exited())
    }

    /// The post at tuwunel once the owner's long poll is parked, the wait for that poll's answer, then a settle.
    func deliver(_ body: String, to room: RoomId, as sender: TestAccount, owner: ProcessRigHost) async throws -> EventId {
        let poll = try await owner.parkedPoll()
        let event = try await rig.post(body, to: room, as: sender, transaction: body.replacingOccurrences(of: " ", with: "-"))
        try await owner.waitForAnswer(to: poll)
        try await rig.settle()
        return event
    }

    /// The post at tuwunel, then a settle; a stopped host's listener holds the answer of its long poll.
    func post(_ body: String, to room: RoomId, as sender: TestAccount) async throws -> EventId {
        let event = try await rig.post(body, to: room, as: sender, transaction: body.replacingOccurrences(of: " ", with: "-"))
        try await rig.settle()
        return event
    }

    /// A process's exit in a twin's terms.
    private static func twinEnd(_ exit: ProcessExit) -> TwinEnd {
        exit == .exited(EXIT_SUCCESS) ? .quitCleanly : .other(String(describing: exit))
    }
}

extension MemoryHomeserver {
    /// The transaction ID of every room message `user`'s device sent that the server answered with success, in arrival
    /// order: the last path segment of each `PUT /rooms/{room}/send/m.room.message/{txnId}`.
    func messageTransactions(of user: ModelAccount) -> [String] {
        exchanges(matching: RequestPattern(.put, pathPrefix: "/_matrix/client/v3/rooms/", caller: .only(.bearer(user.accessToken)))).compactMap {
            exchange in
            guard case .answered(let status, _) = exchange.disposition, (200..<300).contains(status), exchange.request.path.contains("/send/m.room.message/")
            else {
                return nil
            }
            return exchange.request.path.split(separator: "/").last.map(String.init)
        }
    }
}
