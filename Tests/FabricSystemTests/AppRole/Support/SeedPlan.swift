import FabricCore
import FabricJSON
import FabricProtocol
import FabricSync
import Foundation

/// What a seeded root of the `app.*` scenarios holds (ES 1.10): the rooms of one account, the messages of each, the
/// larger rooms first, and the members of the first room. Rooms are listed in index order (room 0 has the newest
/// messages), so a scenario's "first room" is room 0.
struct SeedPlan: Sendable {
    /// The rooms.
    let rooms: Int
    /// Messages in each room that is not large.
    let messagesPerRoom: Int
    /// How many of the first rooms are large.
    let largeRooms: Int
    /// Messages in each large room.
    let largeRoomMessages: Int
    /// Joined members of room 0 besides the account's user.
    let membersInFirstRoom: Int

    /// A plan of `rooms` rooms, `messagesPerRoom` messages each, the first `largeRooms` with `largeRoomMessages`, and
    /// `membersInFirstRoom` members in room 0.
    init(rooms: Int, messagesPerRoom: Int = 0, largeRooms: Int = 0, largeRoomMessages: Int = 0, membersInFirstRoom: Int = 0) {
        self.rooms = rooms
        self.messagesPerRoom = messagesPerRoom
        self.largeRooms = largeRooms
        self.largeRoomMessages = largeRoomMessages
        self.membersInFirstRoom = membersInFirstRoom
    }
}

/// The mixed messages of the seeded rooms (ES-B4 "mixed messages"): short and long plain text, formatted HTML with a
/// link and a code block, an emote and a notice, from another member, in turn.
enum MixedMessage {
    /// The sender of every seeded message.
    static let sender = "@other:fabric.test"

    /// The message of `index` in `room` at `timestamp`, as a sync batch carries it.
    static func event(_ index: Int, in room: RoomId, at timestamp: Int64) throws -> BatchEvent {
        let local = String(room.rawValue.dropFirst().prefix { $0 != ":" })
        let content: String =
            switch index % 5 {
            case 0: #"{"msgtype":"m.text","body":"Message \#(index)"}"#
            case 1:
                #"{"msgtype":"m.text","body":"Message \#(index): a longer paragraph that wraps over several lines of the timeline, so the measured heights differ from row to row and the layout has real work to do as the rows come into view."}"#
            case 2:
                #"{"msgtype":"m.text","body":"Formatted \#(index)","format":"org.matrix.custom.html","formatted_body":"<p><b>Formatted</b> \#(index) with a <a href=\"https://example.org\">link</a></p><pre><code>let value = \#(index)</code></pre>"}"#
            case 3: #"{"msgtype":"m.emote","body":"waves \#(index)"}"#
            default: #"{"msgtype":"m.notice","body":"Notice \#(index)"}"#
            }
        let json = #"{"event_id":"$\#(local)-m\#(index)","type":"m.room.message","sender":"\#(sender)","origin_server_ts":\#(timestamp),"content":\#(content)}"#
        guard case .valid(let event, let raw) = TimelineEvent.decode(try JSONDocument.parse(Array(json.utf8)).root, room: .container(room)) else {
            throw AgentRigError.tool("a seeded message did not decode")
        }
        return BatchEvent(event, raw: raw.bytes)
    }
}
