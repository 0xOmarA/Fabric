import FabricAPI
import FabricCore
import FabricJSON
import FabricTestServer
import Foundation

/// `/sync` answers of a scene that runs as a homeserver (`AppScene(wire: .homeserver)`): the responses the account's
/// owner reads, built as a server sends them, and the answer to the parked `/sync` from a given position.
extension AppScene {
    /// Answers the oldest parked `/sync` from `since` (none: an initial sync) with `response`; false when no such
    /// request is parked.
    func answerSync(from since: String?, with response: ServerResponse) -> Bool {
        var answered = false
        server.update { context in
            guard let parked = context.parked(matching: .sync).first(where: { $0.request.queryValue("since") == since }) else {
                return
            }
            context.answer(parked.exchange, with: .response(response))
            answered = true
        }
        return answered
    }

    /// Fails the oldest parked `/sync` from `since` (none: an initial sync) at the connection with `fault`, with no HTTP
    /// answer; false when no such request is parked.
    func failSync(from since: String?, with fault: ServerFault) -> Bool {
        var failed = false
        server.update { context in
            guard let parked = context.parked(matching: .sync).first(where: { $0.request.queryValue("since") == since }) else {
                return
            }
            context.answer(parked.exchange, with: .fault(fault))
            failed = true
        }
        return failed
    }

    /// The `/sync` requests from `since` (none: initial syncs) the server received so far.
    func syncRequests(from since: String?) -> Int {
        server.exchanges(matching: .sync).count { $0.request.queryValue("since") == since }
    }

    /// Every request the server received so far, whatever its method and path.
    var serverRequests: [ServerExchange] {
        HTTPMethod.allCases.flatMap { server.exchanges(matching: RequestPattern($0, pathPrefix: "/")) }
    }

    /// Whether a `/sync` from `since` is parked at the server now.
    func syncParked(from since: String?) -> Bool {
        server.exchanges(matching: .sync).contains { $0.request.queryValue("since") == since && $0.disposition == .parked }
    }

    /// A `/sync` response moving to `next` with Alice's text `messages` in `room`, and the room's state and member counts
    /// when `joining` (the account's first sync of it: its create event, power levels and both members), so the push
    /// rules decide each message at once.
    nonisolated static func syncResponse(next: String, room: String, messages: [String], joining: Bool, receipt: EventId? = nil) throws -> ServerResponse {
        let alice = alice.rawValue
        let own = me.rawValue
        let state =
            joining
            ? [
                stateEvent("$create", type: "m.room.create", key: "", sender: alice, content: #"{"room_version":"11"}"#),
                stateEvent("$power", type: "m.room.power_levels", key: "", sender: alice, content: #"{"users":{"\#(alice)":100}}"#),
                stateEvent("$alice-join", type: "m.room.member", key: alice, sender: alice, content: #"{"membership":"join"}"#),
                stateEvent("$me-join", type: "m.room.member", key: own, sender: own, content: #"{"membership":"join"}"#),
            ] : []
        let timeline = messages.enumerated().map { index, body in
            #"{"event_id":"$\#(body.replacingOccurrences(of: " ", with: "-"))","type":"m.room.message","sender":"\#(alice)","origin_server_ts":\#(1_700_000_001_000 + index),"content":{"msgtype":"m.text","body":"\#(body)"}}"#
        }
        let summary = joining ? #""summary":{"m.joined_member_count":2,"m.invited_member_count":0},"# : ""
        let ephemeral = receipt.map {
            #""ephemeral":{"events":[{"type":"m.receipt","content":{"\#($0.rawValue)":{"m.read":{"\#(own)":{"ts":1700000002000}}}}}]},"#
        } ?? ""
        let joined =
            #""\#(room)":{\#(summary)\#(ephemeral)"state_after":{"events":[\#(state.joined(separator: ","))]},"timeline":{"events":[\#(timeline.joined(separator: ","))],"limited":false,"prev_batch":"p-\#(next)"}}"#
        let text = #"{"next_batch":"\#(next)","rooms":{"join":{\#(joined)}}}"#
        return .ok(try JSONDocument.parse(Array(text.utf8)).root.decode(JSONValue.self))
    }

    /// A state event at a fixed server time.
    nonisolated private static func stateEvent(_ id: String, type: String, key: String, sender: String, content: String) -> String {
        #"{"event_id":"\#(id)","type":"\#(type)","state_key":"\#(key)","sender":"\#(sender)","origin_server_ts":1700000000000,"content":\#(content)}"#
    }
}
