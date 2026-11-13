package import FabricJSON

/// Subscriptions and the notifications a server pushes (agent access 8.6, 8.7, 17.2), as the SDK client reads them:
/// `subscribe` asks as the negotiated era does (`resources/subscribe` per URI on a 2025 session, one
/// `subscriptions/listen` stream on a 2026-07-28 one), and `notices` answers once the notification it waits for has been
/// read, with every notification of the same method read before it. Every wait is event-driven, never on a clock.
///
/// ```swift
/// try await client.subscribe([events, conversation])
/// let mark = try await client.noticeMark()
/// // ... bob writes, the rig settles ...
/// let seen = try await client.notices(from: mark, until: conversation)
/// #expect(seen.uris.contains(events))
/// ```
extension MCPClientPeer {
    /// Subscribes to `uris` and returns once the server acknowledged; answers the URIs it honoured.
    @discardableResult
    package func subscribe(_ uris: [String]) async throws(HarnessFailure) -> [String] {
        let answer = try await peer.send("subscribe", ["uris": .array(uris.map { .string($0) })])
        return (try? answer.decode([String].self, at: "honored")) ?? []
    }

    /// The index of the next line the server writes to this client, from which `notices(from:)` reads.
    package func noticeMark() async throws(HarnessFailure) -> Int {
        let answer = try await peer.send("server_lines", ["from": .number(JSONNumber(Int.max / 2))])
        return (try? answer.decode(Int.self, at: "next")) ?? 0
    }

    /// Once read, the `count`-th notification of `method` from line `mark` on whose `params.uri` is `uri` (any
    /// notification of `method` when `uri` is `nil`): every notification of `method` read from `mark` up to and
    /// including it.
    package func notices(
        of method: String = "notifications/resources/updated", from mark: Int, until uri: String? = nil, count: Int = 1
    ) async throws(HarnessFailure) -> MCPNotices {
        var arguments: JSONObject = ["from": .number(JSONNumber(mark)), "method": .string(method), "count": .number(JSONNumber(count))]
        if let uri {
            arguments["until"] = .string(uri)
        }
        let answer = try await peer.send("notices", .object(arguments))
        return MCPNotices(notices: (try? answer.member("notices").elements()) ?? [], next: (try? answer.decode(Int.self, at: "next")) ?? mark)
    }

    /// Every line the server wrote to this client from line `mark` on, each as `{method, message}`, without waiting.
    package func writtenLines(from mark: Int) async throws(HarnessFailure) -> [JSONView] {
        let answer = try await peer.send("server_lines", ["from": .number(JSONNumber(mark))])
        return (try? answer.member("lines").elements()) ?? []
    }
}

/// Notifications a client read, oldest first (agent access 17.2).
package struct MCPNotices: Sendable {
    /// Each notification's JSON-RPC message.
    package let notices: [JSONView]
    /// The line index after the last one, for the next read.
    package let next: Int

    /// The `params.uri` of each notification that has one, in order.
    package var uris: [String] {
        notices.compactMap { try? $0.member("params").decode(String.self, at: "uri") }
    }

    /// Notices read.
    package init(notices: [JSONView], next: Int) {
        self.notices = notices
        self.next = next
    }
}
