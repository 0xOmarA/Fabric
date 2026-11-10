import FabricJSON
import FabricTestHarness

/// What the counterparts and the agent's records show of a call (agent access 17.5's "nio shows nothing" and AA-G5's
/// request row): nio's bob reads the server with his own syncs, never through a Fabric host, so a call that had an
/// effect anywhere bob can see it is caught even when no listener logged it as state-changing.
extension MCPScenario {
    /// Where nio's bob stands now: he syncs once (starting on first use), so everything the server had for him is
    /// behind the mark.
    func nioMark() async throws -> NioMark {
        let bob = try await nio(.bob)
        try await bob.syncOnce()
        return NioMark(events: bob.peer.events.count)
    }

    /// What nio's bob received since `mark`, after one more sync, oldest first: each room event, invitation,
    /// undecryptable event and to-device message, as `"<what> <room> <type>"`. A sync answers once the server answered,
    /// and nio reports each event before the sync's own answer, so nothing here waits on time.
    func nioNews(since mark: NioMark) async throws -> [String] {
        let bob = try await nio(.bob)
        try await bob.syncOnce()
        return bob.peer.events.dropFirst(mark.events).compactMap { event in
            guard NioMark.news.contains(event.name) else {
                return nil
            }
            let room = (try? event.data.decode(String.self, at: "room_id")) ?? "-"
            let type = (try? event.data.decode(String.self, at: "type")) ?? (try? event.data.decode(String.self, at: "event_type")) ?? "-"
            return "\(event.name) \(room) \(type)"
        }
    }

    /// How many request rows the agent's `agentRequests` probe lists for the client whose measured name is `name`.
    func requestRows(named name: String) async throws -> Int {
        let answer = try await agent.command("probe", ["probe": "agentRequests"])
        return try answer.member("requests").elements().filter { (try? $0.decode(String.self, at: "name")) == name }.count
    }
}

/// How many events nio's bob had reported when a test took the mark (`MCPScenario.nioMark()`).
struct NioMark: Sendable {
    /// The events the peer had reported.
    let events: Int

    /// The nio peer's events that are news from the server: a room event of any type, an invitation, an event nio
    /// could not decrypt and a to-device message.
    static let news: Set<String> = ["room_message", "room_event", "invite", "undecryptable", "to_device"]
}
