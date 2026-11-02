import FabricCore
import FabricJSON
import FabricProtocol
import FabricStore
import FabricSync

/// Rooms of the room-administration tests, joined into an `AdminHarness` store from a complete snapshot: a create event
/// of a chosen version and type, power levels, the account's and Alice's membership, more members and further state.
enum AdminRooms {
    /// Power levels where Alice is admin and the account is an ordinary member.
    static let aliceAdmin = #"{"users":{"@alice:example.org":100}}"#
    /// Power levels where the account is admin too.
    static let bothAdmin = #"{"users":{"@alice:example.org":100,"@me:example.org":100}}"#

    /// Joins `room`, created by `creator` in `version` with `type` and the `creation` members when given, with `power`,
    /// `extra` state and the joined `others`.
    static func join(
        _ harness: AdminHarness, _ room: RoomId, version: String = "11", type: String? = nil, creator: String = "@alice:example.org",
        creation: String = "", power: String = aliceAdmin, extra: [Decoded<TimelineEvent>] = [], others: [UserId] = []
    ) async throws {
        let typed = type.map { #","type":"\#($0)""# } ?? ""
        var events = try [
            RoomEvents.state(
                "m.room.create", "", #"{"room_version":"\#(version)"\#(typed)\#(creation)}"#, id: "$create-\(room.rawValue)", sender: creator, in: room),
            RoomEvents.state("m.room.power_levels", "", power, id: "$power-\(room.rawValue)", in: room),
            RoomEvents.state("m.room.member", "@alice:example.org", #"{"membership":"join"}"#, id: "$alice-\(room.rawValue)", in: room),
            RoomEvents.state(
                "m.room.member", AdminHarness.me.rawValue, #"{"membership":"join"}"#, id: "$me-\(room.rawValue)", sender: AdminHarness.me.rawValue,
                in: room),
        ]
        for (index, other) in others.enumerated() {
            events.append(
                try RoomEvents.state(
                    "m.room.member", other.rawValue, #"{"membership":"join"}"#, id: "$other\(index)-\(room.rawValue)", sender: other.rawValue, in: room))
        }
        let delta = try RoomEvents.join(RoomEvents.fullSnapshot(events + extra), in: room)
        try await harness.write { txn throws(StoreFailure) in
            try txn.isolated(.room(room)) { txn throws(StoreFailure) in
                _ = try RoomStateIngest(account: AdminHarness.me).apply(delta, from: .stream(.incremental(.unobserved)), in: &txn)
            }
        }
    }

    /// A state event of `room` under `key` with a unique ID.
    static func state(_ type: String, _ key: String, _ content: String, in room: RoomId) throws -> Decoded<TimelineEvent> {
        try RoomEvents.state(type, key, content, id: "$\(type)-\(key)-\(room.rawValue)", in: room)
    }

    /// A state event of `room` under the empty key with a unique ID.
    static func state(_ type: String, _ content: String, in room: RoomId) throws -> Decoded<TimelineEvent> {
        try state(type, "", content, in: room)
    }
}
