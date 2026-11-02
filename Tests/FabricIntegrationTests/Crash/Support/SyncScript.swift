import FabricCore
import FabricTestServer
import Foundation

/// The `/sync` history of PN-S4's crash matrix, as a homeserver would serve it to the account `@me` in four rooms with
/// `@bob` (docs/architecture/10-process-and-notifications.md PN-S4):
///
/// | From | Answer | Next |
/// |------|--------|------|
/// | no `since` | the four rooms' state, no messages | `s0` |
/// | `s0` | bob's message `early` in the first room | `s1` |
/// | `s1` | response A: messages `msg-a01` to `msg-a10` across the four rooms (two segments under the owner's budget of two rooms per segment), and the account's read receipt at `early` | `s2` |
/// | `s2` | response B: messages `msg-b01` to `msg-b10` across the first two rooms (one segment) | `s3` |
/// | `s3` | nothing: the request parks | |
///
/// The same `since` always gets the same bytes, so a successor that requests a response again (its position was not
/// committed) gets what the killed owner got.
enum SyncScript {
    /// A position the engine requests from.
    enum Token: String, Sendable, Hashable, CaseIterable {
        /// No position: the initial sync.
        case initial
        /// After the rooms' state.
        case s0
        /// After `early`.
        case s1
        /// After response A.
        case s2
        /// After response B; nothing follows.
        case s3

        /// The `since` value of a request from the position; none for the initial sync.
        var since: String? {
            switch self {
            case .initial: nil
            case .s0, .s1, .s2, .s3: rawValue
            }
        }

        /// The position of a request's `since`; absent for a value the script never hands out.
        init?(since: String?) {
            guard let since else {
                self = .initial
                return
            }
            guard let token = Token(rawValue: since), token != .initial else {
                return nil
            }
            self = token
        }
    }

    /// The rooms.
    static let rooms = ["!r1:example.org", "!r2:example.org", "!r3:example.org", "!r4:example.org"]
    /// The earlier message, withdrawn by the account's receipt in response A.
    static let early = "early"
    /// The bodies of response A's messages.
    static let responseA = (1...10).map { "msg-a" + (($0 < 10) ? "0" : "") + String($0) }
    /// The bodies of response B's messages.
    static let responseB = (1...10).map { "msg-b" + (($0 < 10) ? "0" : "") + String($0) }
    /// Every message the matrix expects presented once.
    static let presented = responseA + responseB
    /// The server time of every event.
    static let timestamp = MemoryHomeserver.defaultEpoch.milliseconds

    /// A route answering the `/sync` requests from the positions in `answering` with the script's response on arrival,
    /// and parking the rest (a test answers a parked one with `server.answer(.sync, with: response(after:))`).
    static func route(answering: Set<Token>) -> MemoryRoute {
        MemoryRoute("sync-script", serving: .sync) { request, _ in
            guard let token = Token(since: request.queryValue("since")), answering.contains(token), let response = response(after: token) else {
                return .park
            }
            return .answer(.response(response))
        }
    }

    /// The answer to a request from `token`; absent from `s3`, which nothing answers.
    static func response(after token: Token) -> ServerResponse? {
        let body: String
        switch token {
        case .initial:
            body = sync(next: .s0, rooms: rooms.map { room($0, state: state(of: $0), timeline: []) })
        case .s0:
            body = sync(next: .s1, rooms: [room(rooms[0], state: [], timeline: [message(early, in: rooms[0])])])
        case .s1:
            body = sync(next: .s2, rooms: spread(responseA, over: rooms, receiptAt: early))
        case .s2:
            body = sync(next: .s3, rooms: spread(responseB, over: Array(rooms.prefix(2)), receiptAt: nil))
        case .s3:
            return nil
        }
        return ServerResponse(status: 200, body: .bytes(Array(body.utf8), contentType: "application/json"))
    }

    /// The event ID of the message whose body is `body`.
    static func eventId(of body: String) -> String {
        "$" + body
    }

    /// The rooms of a response carrying `bodies` round-robin over `targets`, the first with the account's read receipt
    /// at `receiptAt` when one is given.
    private static func spread(_ bodies: [String], over targets: [String], receiptAt: String?) -> [String] {
        targets.enumerated().map { index, room in
            let timeline = bodies.enumerated().filter { $0.offset % targets.count == index }.map { message($0.element, in: room) }
            let receipt = index == 0 ? receiptAt.map { [self.receipt(at: $0)] } ?? [] : []
            return self.room(room, state: [], timeline: timeline, ephemeral: receipt)
        }
    }

    /// A whole response.
    private static func sync(next: Token, rooms: [String]) -> String {
        #"{"next_batch":"\#(next.rawValue)","to_device":{"events":[]},"account_data":{"events":[]},"rooms":{"join":{\#(rooms.joined(separator: ","))}}}"#
    }

    /// One joined room of a response.
    private static func room(_ id: String, state: [String], timeline: [String], ephemeral: [String] = []) -> String {
        #""\#(id)":{"summary":{"m.joined_member_count":2,"m.invited_member_count":0},"state_after":{"events":[\#(state.joined(separator: ","))]},"timeline":{"events":[\#(timeline.joined(separator: ","))],"limited":false,"prev_batch":"p_\#(id)"},"ephemeral":{"events":[\#(ephemeral.joined(separator: ","))]}}"#
    }

    /// The state of `room`: its creation by bob and the joins of bob (named) and the account.
    private static func state(of room: String) -> [String] {
        let tag = room.dropFirst().prefix { $0 != ":" }
        return [
            stateEvent("$create_\(tag)", type: "m.room.create", key: "", content: #"{"room_version":"11"}"#),
            stateEvent("$bob_\(tag)", type: "m.room.member", key: PipelineOwner.bob.rawValue, content: #"{"membership":"join","displayname":"Bob"}"#),
            stateEvent(
                "$me_\(tag)", type: "m.room.member", key: PipelineOwner.me.rawValue, content: #"{"membership":"join","displayname":"Me"}"#, sender: PipelineOwner.me.rawValue),
        ]
    }

    /// A state event, sent by bob unless `sender` says otherwise.
    private static func stateEvent(_ id: String, type: String, key: String, content: String, sender: String = PipelineOwner.bob.rawValue) -> String {
        #"{"event_id":"\#(id)","type":"\#(type)","state_key":"\#(key)","sender":"\#(sender)","origin_server_ts":\#(timestamp),"content":\#(content)}"#
    }

    /// Bob's text message `body` in `room`, received a second after it was sent.
    private static func message(_ body: String, in room: String) -> String {
        #"{"event_id":"\#(eventId(of: body))","type":"m.room.message","sender":"\#(PipelineOwner.bob.rawValue)","origin_server_ts":\#(timestamp),"content":{"msgtype":"m.text","body":"\#(body)"},"unsigned":{"age":1000}}"#
    }

    /// The account's unthreaded read receipt at the message `body`.
    private static func receipt(at body: String) -> String {
        #"{"type":"m.receipt","content":{"\#(eventId(of: body))":{"m.read":{"\#(PipelineOwner.me.rawValue)":{"ts":\#(timestamp)}}}}}"#
    }
}
