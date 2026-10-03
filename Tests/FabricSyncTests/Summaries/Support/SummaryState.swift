import FabricCore
import FabricJSON
import FabricProtocol
import Foundation

/// State events for summary tests, with event IDs unique per room (an event ID belongs to the first room it
/// arrives in, DC 3.1, so rooms of one store cannot share IDs).
enum SummaryState {
    /// One state event of `room`.
    static func event(
        _ type: String, _ key: String, _ content: String, in room: RoomId, sender: String = "@alice:example.org", timestamp: Int64 = 1_700_000_000_000
    ) throws -> Decoded<TimelineEvent> {
        let id = "$\(localpart(room))_\(type)_\(key)".replacingOccurrences(of: ":", with: "_").replacingOccurrences(of: "@", with: "u")
            .replacingOccurrences(of: "!", with: "r")
        return try RoomEvents.decode(
            """
            {"event_id":"\(id)","type":"\(type)","state_key":"\(key)","sender":"\(sender)","origin_server_ts":\(timestamp),\
            "content":\(content)}
            """, in: room)
    }

    /// The create event, optionally of a room type such as `m.space` and naming a predecessor.
    static func create(in room: RoomId, type: String? = nil, predecessor: RoomId? = nil) throws -> Decoded<TimelineEvent> {
        let typeMember = type.map { #","type":"\#($0)""# } ?? ""
        let predecessorMember = predecessor.map { #","predecessor":{"room_id":"\#($0.rawValue)"}"# } ?? ""
        return try event("m.room.create", "", #"{"room_version":"11"\#(typeMember)\#(predecessorMember)}"#, in: room)
    }

    /// A member event.
    static func member(_ member: TestMember, in room: RoomId) throws -> Decoded<TimelineEvent> {
        let name = member.displayName.map { #","displayname":"\#($0)""# } ?? ""
        return try event("m.room.member", member.user, #"{"membership":"\#(member.membership)"\#(name)}"#, in: room, sender: member.user)
    }

    /// A room created by Alice with power levels and the account joined, plus `members` and `extra` state.
    static func room(
        _ room: RoomId, type: String? = nil, predecessor: RoomId? = nil, members: [TestMember] = [], extra: [Decoded<TimelineEvent>] = []
    ) throws -> [Decoded<TimelineEvent>] {
        let base = [
            try create(in: room, type: type, predecessor: predecessor),
            try event("m.room.power_levels", "", #"{"users":{"@alice:example.org":100}}"#, in: room),
            try member(TestMember("@me:example.org", "join", name: "Me"), in: room),
        ]
        return try base + members.map { try member($0, in: room) } + extra
    }

    /// The local part of a room ID.
    private static func localpart(_ room: RoomId) -> String {
        String(room.rawValue.dropFirst().prefix { $0 != ":" })
    }
}

/// A member of a test room.
struct TestMember: Sendable {
    /// The user ID text.
    let user: String
    /// The membership.
    let membership: String
    /// The display name, when set.
    let displayName: String?

    /// A member.
    init(_ user: String, _ membership: String, name: String? = nil) {
        self.user = user
        self.membership = membership
        displayName = name
    }
}
