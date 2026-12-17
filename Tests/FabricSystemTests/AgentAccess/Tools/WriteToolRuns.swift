import FabricCore
import FabricJSON
import FabricTestHarness
import Testing

/// What the writing tools' scenario files share (agent access 15.6 to 15.14): a call whose command makes news at the
/// server, returned once the app host consumed that news, so the operation's report reads the state the store reached
/// with no wait on time; the report `get_operation` reads; and the reads of another Matrix client (bob or carol at the
/// server) that show what the call changed.
extension MCPScenario {
    /// A real operation that waits for approval before the owner can import it.
    func pendingRename(in room: RoomId, through client: MCPClientPeer) async throws -> (operation: String, step: String) {
        let answer = try await client.callTool(
            "rename_conversation",
            arguments: ["conversation": .string(room.rawValue), "name": "Approved rename", "wait_seconds": 0])
        let report = try answer.member("structured")
        #expect(try report.decode(String.self, at: "state") == "waiting")
        try await settle()
        let steps = try postedSteps()
        #expect(steps.count == 1)
        return (try report.decode(String.self, at: "operation"), try #require(steps.first))
    }

    func nameEvent(in room: RoomId) async throws -> String? {
        try await rig.state(of: room, as: world.bob).first { $0.type == "m.room.name" }?.event
    }

    /// Calls `tool` with `arguments` and `wait_seconds: 0` through `client` and returns the call's structured report once
    /// the app host read the news the command made (`atServer`). A call refused, or answered with nothing to send,
    /// throws at once instead of waiting on news that cannot come.
    func callReadingItsNews(_ tool: String, _ arguments: JSONObject, through client: MCPClientPeer) async throws -> JSONView {
        var call = arguments
        call["wait_seconds"] = 0
        var report: JSONView?
        try await atServer {
            let answer = try await client.callTool(tool, arguments: call)
            guard let structured = try? answer.member("structured"), (try? structured.decode(String.self, at: "operation")) != nil else {
                throw WriteToolRunFailure.nothingSubmitted(tool, ToolCallAnswer(answer).leadingCode)
            }
            report = structured
        }
        guard let report else {
            throw WriteToolRunFailure.nothingSubmitted(tool, "")
        }
        return report
    }

    /// The report of the operation `call` started, as `get_operation` reads it now.
    func report(of call: JSONView, through client: MCPClientPeer) async throws -> JSONView {
        let operation = try call.decode(String.self, at: "operation")
        return try await client.callTool("get_operation", arguments: ["operation": .string(operation)]).member("structured")
    }

    /// `event`'s content in `room` as `viewer` reads it at the server.
    func eventContent(_ event: String, in room: RoomId, as viewer: TestAccount) async throws -> JSONView {
        let response = try await rig.tenant.request(
            RawAdminRequest(method: .get, path: "/_matrix/client/v3/rooms/\(room.rawValue)/event/\(event)"), as: viewer
        ).requiring(status: 200..<300, path: "event")
        return try response.document().root.member("content")
    }

    /// The content of `room`'s state event of `type` at the empty key as `viewer` reads it at the server.
    func stateContent(_ type: String, in room: RoomId, as viewer: TestAccount) async throws -> JSONView {
        let response = try await rig.tenant.request(
            RawAdminRequest(method: .get, path: "/_matrix/client/v3/rooms/\(room.rawValue)/state/\(type)/"), as: viewer
        ).requiring(status: 200..<300, path: "state")
        return try response.document().root
    }

    /// `user`'s membership in `room` as `viewer` reads its member event at the server.
    func membership(of user: UserId, in room: RoomId, as viewer: TestAccount) async throws -> String {
        let response = try await rig.tenant.request(
            RawAdminRequest(method: .get, path: "/_matrix/client/v3/rooms/\(room.rawValue)/state/m.room.member/\(user.rawValue)"), as: viewer
        ).requiring(status: 200..<300, path: "member")
        return try response.document().root.decode(String.self, at: "membership")
    }

    /// A room `creator` makes at the server with `body` as its `createRoom` request, claimed for the tenant.
    func createRoom(by creator: TestAccount, _ body: JSONObject) async throws -> RoomId {
        let created = try await rig.tenant.request(RawAdminRequest(method: .post, path: "/_matrix/client/v3/createRoom", body: .object(body)), as: creator)
            .requiring(status: 200..<300, path: "createRoom")
        let room = try created.document().root.decode(RoomId.self, at: "room_id")
        await rig.tenant.claim(room)
        return room
    }
}

extension MCPScenario {
    /// Where the listener log of each host still running stands now, by host name, for `requests(since:where:)`.
    func listenerMarks() async throws -> [String: Int] {
        var marks: [String: Int] = [:]
        for host in rig.launched where !host.system.hasExited {
            marks[host.name] = try await host.listener.logMark()
        }
        return marks
    }

    /// The finished requests that `selected` picks among those every host still running sent since `marks`, with their
    /// query parameters, so a test reads what a request asked for (a join's servers).
    func requests(since marks: [String: Int], where selected: @escaping (ProxyLogEntry) -> Bool) async throws -> [ProxyLogEntry] {
        var entries: [ProxyLogEntry] = []
        for host in rig.launched where !host.system.hasExited {
            entries += try await host.listener.finishedLog(since: marks[host.name] ?? 0, where: selected)
        }
        return entries
    }
}

extension MCPScenario {
    /// How far the rig's clocks move while a call waits for its operation's end (`callWaitingForItsEnd`): past the
    /// owner's commit-signal windows (`CommitSignalPoster`, 100 ms after a commit on the owner's own clock), which carry
    /// the owner's commits to the agent when the app owns the account, and well inside the call's `wait_seconds`.
    static let commitSignalWindows: Duration = .seconds(1)

    /// The host that owns alice's account now: the app while it runs, else the serving agent.
    var owningHost: ProcessRigHost {
        rig.launched.last { $0.role == .app && !$0.system.hasExited } ?? agent
    }

    /// Calls `tool` with `arguments` through `client` with the call left to wait for its operation's end
    /// (`wait_seconds`, 10 when `arguments` leave it out, as a client that never names it gets), and returns the call's
    /// structured report. The call runs beside the test, which moves the rig through each step the call depends on,
    /// each one an event rather than a time: the agent's `commandsSubmitted` signal (the call submitted its command); a
    /// settle, which carries that signal to the owner, which imports and sends the command; the answer of the owner's
    /// long poll parked before the call (the command made news at the server); a settle, in which the owner reads it;
    /// and a move of the rig's clocks by `commitSignalWindows`. With the app as owner the agent reads the app's commits
    /// from the app's `storeCommitted` signals, which the app posts on the trailing edge of a 100 ms window of its own
    /// clock and the rig carries between hosts only while it settles or moves the clocks, so a call left waiting while
    /// the rig stands still never returns.
    func callWaitingForItsEnd(_ tool: String, _ arguments: JSONObject, through client: MCPClientPeer) async throws -> JSONView {
        let owner = owningHost
        try await rig.settle()
        let poll = try await owner.parkedPoll()
        let submittedBefore = agent.events(named: "signal").filter { Self.isSubmission($0.data) }.count
        async let answer = client.callTool(tool, arguments: arguments)
        var submissions = 0
        _ = try await agent.next(event: "signal") { data in
            guard Self.isSubmission(data) else {
                return false
            }
            submissions += 1
            return submissions > submittedBefore
        }
        try await rig.settle()
        try await owner.waitForAnswer(to: poll)
        try await rig.settle()
        try await rig.advance(by: Self.commitSignalWindows)
        return try await answer.member("structured")
    }

    /// Whether a host's `signal` event is a `commandsSubmitted`: commands written to an account's inbox.
    private static func isSubmission(_ data: JSONView) -> Bool {
        (try? data.decode(String.self, at: "signal")) == "commandsSubmitted"
    }

    /// Makes `change` at the server and returns once the host that owns alice's account consumed its news, whichever host
    /// that is (`atServer` waits for the app's): the owner's long poll parked before the change is the one its news
    /// answers. A change the server refuses throws from `change` itself.
    func atServerForTheOwner(_ change: () async throws -> Void) async throws {
        let owner = owningHost
        try await rig.settle()
        let poll = try await owner.parkedPoll()
        try await change()
        try await rig.settle()
        try await owner.waitForAnswer(to: poll)
        try await rig.settle()
    }

    /// The kinds of the live intents of alice's account store, as the owning host's `intents` probe lists them: a
    /// failed intent stays live (and holds its serial lane) until it is retried, cancelled or taken off.
    func ownerIntentKinds() async throws -> [String] {
        let answer = try await owningHost.command("probe", ["probe": "intents", "account": .string(world.alice.key.rawValue)])
        return try answer.member("intents").elements().map { try $0.decode(String.self, at: "kind") }
    }

    /// The labelled rows of each open step of alice's account, oldest first, as the step itself names them (`Person`,
    /// `Conversation`, `Invited by`): each row's label and its value's identifier or text, read from the step's opened
    /// body through the agent host's `accessSteps` probe.
    func stepRows() async throws -> [[String: String]] {
        let answer = try await agent.command("probe", ["probe": "accessSteps", "account": .string(world.alice.key.rawValue)])
        return try answer.member("steps").elements().map { step in
            var rows: [String: String] = [:]
            for row in try step.member("body").member("rows").elements() {
                let value = try row.member("value")
                let text = try (try? value.decode(String.self, at: "user")) ?? (try? value.decode(String.self, at: "room")) ?? value.decode(String.self, at: "data")
                rows[try row.decode(String.self, at: "label")] = text
            }
            return rows
        }
    }

    /// `event` in `room` as `viewer` reads it at the server, whole: its type, content and the rest.
    func serverEvent(_ event: String, in room: RoomId, as viewer: TestAccount) async throws -> JSONView {
        try await rig.tenant.request(RawAdminRequest(method: .get, path: "/_matrix/client/v3/rooms/\(room.rawValue)/event/\(event)"), as: viewer)
            .requiring(status: 200..<300, path: "event").document().root
    }

    /// Answers each matching request at the owning host's listener with `status` and the Matrix error `code`, never
    /// forwarding it: the server's refusal as a test needs it, for the next `times` matching requests.
    func refuseAtOwner(_ method: HTTPMethod, path: String, status: Int, code: String, times: Int = 1) async throws {
        let body: JSONValue = ["errcode": .string(code), "error": "refused by the test"]
        _ = try await owningHost.listener.addRule(
            ProxyMatch(method: method, path: path), .replace(ReplacementResponse(status: status, body: .json(body)), forward: .never), times: times)
    }
}

/// Why a writing tool's run could not go on.
enum WriteToolRunFailure: Error, Equatable {
    /// The call started no operation, so no news would come: the tool and the code its answer led with.
    case nothingSubmitted(String, String)
}
