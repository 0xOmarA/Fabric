package import FabricJSON
internal import Foundation

/// One tool call a peer runs in the background with a progress token (agent access 7.3, 17.2): the test moves the
/// server's clock while the call runs, reads the `notifications/progress` the server wrote for it, abandons it (the SDK
/// sends `notifications/cancelled`) or waits for its result. Every read is event-driven: the peer answers once what it
/// waits for arrived, never after a deadline.
///
/// ```swift
/// let call = try await client.startCall("fixture_long", arguments: ["steps": 3, "step_ms": 900])
/// try await rig.advance(by: .milliseconds(900))
/// let seen = try await call.progress(atLeast: 1)
/// ```
package struct MCPBackgroundCall: Sendable {
    /// The peer running it.
    let client: MCPClientPeer
    /// The peer's number for it.
    let number: Int

    /// The progress values the server wrote for the call, once at least `count` arrived, in arrival order.
    package func progress(atLeast count: Int = 0) async throws(HarnessFailure) -> [Int64] {
        let answer = try await client.peer.send("call_progress", ["call": .number(JSONNumber(number)), "count": .number(JSONNumber(count))])
        return (try? answer.decode([Int64].self, at: "progress")) ?? []
    }

    /// Abandons the call: the SDK cancels its request with `notifications/cancelled`.
    package func cancel() async throws(HarnessFailure) {
        _ = try await client.peer.send("cancel_call", ["call": .number(JSONNumber(number))])
    }

    /// The call's result once it arrives: `is_error`, `structured` and every `progress` value written before it.
    package func finish() async throws(HarnessFailure) -> JSONView {
        try await client.peer.send("finish_call", ["call": .number(JSONNumber(number))])
    }
}

extension MCPClientPeer {
    /// Starts `name` with `arguments` and a progress token in the background; returns once the request is written.
    package func startCall(_ name: String, arguments: JSONObject) async throws(HarnessFailure) -> MCPBackgroundCall {
        let answer = try await peer.send("start_call", ["name": .string(name), "arguments": .object(arguments)])
        return MCPBackgroundCall(client: self, number: (try? answer.decode(Int.self, at: "call")) ?? 0)
    }
}

/// One round of a `tools/call` that may answer `input_required` (agent access 4.7, 7.4): the input request keys and
/// the `requestState` to carry, or the call's answer.
package enum MCPCallRound: Sendable {
    /// The server asked for input: the keys of its requests and the state to send back.
    case inputRequired(keys: [String], requestState: String)
    /// The call answered: `is_error`, `structured`, `content` and `meta` as the SDK read them.
    case answered(JSONView)
}

extension MCPClientPeer {
    /// Connects through `server` in `era`, declaring form elicitation and answering every form with `answer`
    /// (`accept` with Confirm ticked, or `decline`), so the server may ask by MRTR or `elicitation/create`.
    package func connect(_ server: MCPServerCommand, era: MCPClientEra, answeringForms answer: String) async throws(HarnessFailure) {
        let arguments: JSONObject = [
            "command": .string(server.executable.path(percentEncoded: false)), "args": .array(server.arguments.map { .string($0) }),
            "era": .string(era.rawValue), "label": .string(server.label), "elicitation": .string(answer),
        ]
        _ = try await peer.send("connect", .object(arguments))
    }

    /// One round of `name` with `arguments`: with `requestState` it carries that state and `answer` to each of `keys`.
    package func callRound(
        _ name: String, arguments: JSONObject, requestState: String? = nil, answer: String? = nil, keys: [String] = []
    ) async throws(HarnessFailure) -> MCPCallRound {
        var command: JSONObject = ["name": .string(name), "arguments": .object(arguments)]
        if let requestState {
            command["request_state"] = .string(requestState)
        }
        if let answer {
            command["answer"] = .string(answer)
            command["keys"] = .array(keys.map { .string($0) })
        }
        let result = try await peer.send("call_tool_rounds", .object(command))
        guard (try? result.decode(Bool.self, at: "input_required")) == true else {
            return .answered(result)
        }
        return .inputRequired(
            keys: (try? result.decode([String].self, at: "keys")) ?? [], requestState: (try? result.decode(String.self, at: "request_state")) ?? "")
    }
}
