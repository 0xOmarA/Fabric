import FabricCore
import FabricJSON
import FabricProtocol
import FabricStore
import FabricSync

/// Rooms of an upgrade chain written to an `AdminHarness` store as a complete snapshot delivers them (DC 9.8): a create
/// event with the content and sender a test names, the account's own join, and the test's other state events.
enum UpgradeRooms {
    /// The account.
    static let me = AdminHarness.me

    /// Joins `room` with an `m.room.create` of `create` sent by `creator`, the account's join and `extra`.
    static func join(_ room: RoomId, create: String, creator: String, extra: [Decoded<TimelineEvent>] = [], in harness: AdminHarness) async throws {
        let tag = room.rawValue.dropFirst().prefix { $0 != ":" }
        let events =
            [
                try RoomEvents.state("m.room.create", "", create, id: "$create-\(tag)", sender: creator, in: room),
                try RoomEvents.state("m.room.member", me.rawValue, #"{"membership":"join"}"#, id: "$me-\(tag)", sender: me.rawValue, in: room),
            ] + extra
        let delta = try RoomEvents.join(RoomEvents.fullSnapshot(events), in: room)
        try await harness.write { txn throws(StoreFailure) in
            try txn.isolated(.room(room)) { txn throws(StoreFailure) in
                _ = try RoomStateIngest(account: me).apply(delta, from: .stream(.incremental(.unobserved)), in: &txn)
            }
        }
    }

    /// An `m.room.tombstone` of `room` naming `replacement` (raw text, so a test can name an invalid one), sent by
    /// `sender` as event `id`.
    static func tombstone(_ replacement: String, sender: String, id: String, in room: RoomId) throws -> Decoded<TimelineEvent> {
        try RoomEvents.state("m.room.tombstone", "", #"{"body":"This room has moved","replacement_room":"\#(replacement)"}"#, id: id, sender: sender, in: room)
    }

    /// The links of `room` as the harness's store holds them.
    static func links(of room: RoomId, in harness: AdminHarness) async throws -> RoomUpgradeLinks {
        try await harness.read { snapshot throws(StoreFailure) in try RoomUpgradeLinks.read(room, account: me, in: snapshot) }
    }
}
