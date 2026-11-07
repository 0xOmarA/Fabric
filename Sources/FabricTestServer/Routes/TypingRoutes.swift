import FabricCore
import FabricJSON

/// Typing notifications, as tuwunel 1.9.3 keeps them (`api/client/typing.rs`, `service/rooms/typing`), so a client's
/// typing indicator and a peer's typing run on the in-process server (DESIGN.md 5.2 row 3).
///
/// - `PUT /rooms/{roomId}/typing/{userId}` with `{"typing": true, "timeout": <ms>}` marks the caller typing in the room
///   until the server's wall clock passes now plus the timeout clamped to 15 to 45 seconds (tuwunel's
///   `typing_client_timeout_min_s` and `_max_s` defaults); `{"typing": false}` ends it. Each such request is a typing
///   change of the room at a new stream position, a stop of a user who was not typing too, as tuwunel counts it. A body
///   without `typing`, or `typing: true` without `timeout`, is 400 `M_BAD_JSON` (ruma's request body); a `userId` that
///   is not the caller is 403 `M_FORBIDDEN`, and so is a caller not joined to the room.
/// - A typing user whose deadline the wall clock has passed (strictly, as tuwunel compares) is dropped when the model
///   next reads the room's typing for a `/sync`, which is a typing change at a new stream position, as tuwunel's
///   `typings_maintain` drops it on a read: an expiry answers no parked `/sync` by itself, only the next arrival or write
///   that reads the room shows it, so expiry needs no timer on the server clock.
/// - A joined room's `ephemeral` in `/sync` gives `m.typing` with the users typing now (`user_ids`, sorted, the caller
///   included) whenever the room's last typing change is after `since`, and in an initial `/sync` whenever the room ever
///   had one, as tuwunel's `gather_typing_events` gives it, after the room's `m.receipt`.
///
/// Not modelled: tuwunel leaves out the users the reader ignores (`m.ignored_user_list`), and keeps typing in memory
/// only. The clamp and the expiry are tuwunel's code and default configuration, not checked against the farm's tuwunel,
/// whose bounds are raised to a year so no interop test meets an expiry (`TuwunelConfiguration`), and a check of
/// them would wait on real time.
extension ModelState {
    /// tuwunel's shortest typing timeout, `typing_client_timeout_min_s` = 15.
    static let shortestTypingTimeout = Duration.seconds(15)
    /// tuwunel's longest typing timeout, `typing_client_timeout_max_s` = 45.
    static let longestTypingTimeout = Duration.seconds(45)

    /// `PUT /rooms/{roomId}/typing/{userId}`.
    mutating func setTyping(_ room: String, user: String, _ request: ModelRequest, by device: DeviceRef, now: ServerInstant)
        throws(ModelRefusal) -> ServerResponse
    {
        let body = try request.requireJSON()
        guard case .bool(let typing)? = body.field("typing") else {
            throw .badJSON("missing field `typing`")
        }
        let timeout: Duration?
        if typing {
            guard let milliseconds = body.field("timeout")?.integerValue, milliseconds >= 0 else {
                throw .badJSON("missing field `timeout`")
            }
            timeout = min(max(.milliseconds(milliseconds), Self.shortestTypingTimeout), Self.longestTypingTimeout)
        } else {
            timeout = nil
        }
        guard user == device.user else {
            throw .forbidden("You cannot update typing status of other users.")
        }
        guard rooms[room]?.membership(of: device.user) == "join" else {
            throw .forbidden("You are not in this room.")
        }
        var record = self.typing[room] ?? RoomTyping()
        record.deadlines[user] = timeout.map { now.advanced(by: $0) }
        record.position = nextPosition()
        self.typing[room] = record
        return .ok(.members([]))
    }

    /// Drops every typing user whose deadline `now` has passed, each room that loses one changing at a new stream
    /// position, as tuwunel's `typings_maintain` does when a `/sync` reads the room.
    mutating func expireTyping(now: ServerInstant) {
        for room in typing.keys.sorted() {
            guard var record = typing[room], record.deadlines.values.contains(where: { $0 < now }) else {
                continue
            }
            record.deadlines = record.deadlines.filter { !($0.value < now) }
            record.position = nextPosition()
            typing[room] = record
        }
    }

    /// The `m.typing` ephemeral event of `room` for a `/sync` from `since` (an initial one when absent): the users typing
    /// now, when the room's last typing change is after `since`; `nil` otherwise.
    func typingEvent(of room: String, after since: Int?) -> JSONValue? {
        guard let record = typing[room], record.position > (since ?? 0) else {
            return nil
        }
        let users = record.deadlines.keys.sorted().map(JSONValue.string)
        return .members([
            ModelMember("content", .members([ModelMember("user_ids", .array(users))])), ModelMember("type", "m.typing"),
        ])
    }
}

/// Who is typing in one room.
struct RoomTyping {
    /// Each typing user's deadline on the server's wall clock, by user ID text.
    var deadlines: [String: ServerInstant] = [:]
    /// The stream position of the room's last typing change: a start, a stop or an expiry; 0 before the first.
    var position = 0
}
