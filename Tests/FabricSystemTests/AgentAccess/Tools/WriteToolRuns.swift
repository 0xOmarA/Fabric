import FabricCore
import FabricJSON
import FabricTestHarness

/// What the writing tools' scenario files share (agent access 15.6 to 15.14): a call whose command makes news at the
/// server, returned once the app host consumed that news, so the operation's report reads the state the store reached
/// with no wait on time; the report `get_operation` reads; and the reads of another Matrix client (bob or carol at the
/// server) that show what the call changed.
extension MCPScenario {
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

/// Why a writing tool's run could not go on.
enum WriteToolRunFailure: Error, Equatable {
    /// The call started no operation, so no news would come: the tool and the code its answer led with.
    case nothingSubmitted(String, String)
}
