internal import FabricCore
internal import FabricJSON
internal import FabricProtocol
internal import FabricStore

/// One room's row of `room_directory_tri` and `room_directory_word` (DC 14.6): the room's name, its canonical and
/// alternative aliases, its topic, and for DMs and rooms of up to 10 members the members' display names and IDs,
/// so the quick switcher finds an unnamed DM by its member, offline (SEARCH-06).
///
/// These are names already plaintext in room state; only message text goes through the blind index.
struct RoomDirectoryRow: Sendable, Equatable {
    /// The most members a room may have for their names to be listed.
    static let memberLimit = 10

    /// `m.room.name`.
    let name: String
    /// Canonical and alternative aliases, space-separated.
    let aliases: String
    /// `m.room.topic`.
    let topic: String
    /// Members' display names and IDs, one member per line.
    let members: String
}

/// Maintains the room directory.
enum RoomDirectory {
    /// Rewrites `room`'s row from room state, or removes it when the account is no longer in the room.
    static func refresh(_ room: RoomNid, in txn: inout WriteTransaction) throws(StoreFailure) {
        try txn.execute(RoomDirectoryDelete.trigram, room, effect: .bookkeeping)
        try txn.execute(RoomDirectoryDelete.word, room, effect: .bookkeeping)
        guard let row = try computed(room, in: txn) else {
            return
        }
        let values = Parameters(room, row.name, row.aliases, row.topic, row.members)
        try txn.execute(RoomDirectoryWrite.insertTrigram, values, effect: .bookkeeping)
        try txn.execute(RoomDirectoryWrite.insertWord, values, effect: .bookkeeping)
    }

    /// The row `room` should have; nil for a room the account left, was banned from, only reads without joining, or never
    /// knew.
    static func computed<Store: SearchReading & ~Copyable>(_ room: RoomNid, in store: borrowing Store) throws(StoreFailure)
        -> RoomDirectoryRow?
    {
        guard let code = try store.query(DirectorySQL.ownMembership, room).first, let membership = OwnMembership(rawValue: code) else {
            return nil
        }
        switch membership {
        case .joined:
            return try joinedRow(room, in: store)
        case .invited, .knocked:
            return try strippedRow(room, in: store)
        case .left, .banned, .outsider:
            return nil
        }
    }

    /// A joined room's row from its current state and members.
    private static func joinedRow<Store: SearchReading & ~Copyable>(_ room: RoomNid, in store: borrowing Store) throws(StoreFailure)
        -> RoomDirectoryRow
    {
        let description = RoomDescriptionText(
            name: try stateContent(room, "m.room.name", in: store), alias: try stateContent(room, "m.room.canonical_alias", in: store),
            topic: try stateContent(room, "m.room.topic", in: store))
        let present = try store.query(DirectorySQL.presentMembers, room).first ?? 0
        let direct = (try store.query(DirectorySQL.directness, room).first ?? 1) == 2
        var members = ""
        if direct || present <= Int64(RoomDirectoryRow.memberLimit) {
            members = try store.query(
                DirectorySQL.smallRoomMembers, Parameters(room, Int64(RoomDirectoryRow.memberLimit + 1))
            ).map { member in [member.displayName, member.userId].compactMap { $0 }.joined(separator: " ") }
                .joined(separator: "\n")
        }
        return RoomDirectoryRow(name: description.name, aliases: description.aliases, topic: description.topic, members: members)
    }

    /// The content of `room`'s valid state event of `type` with an empty state key.
    private static func stateContent<Store: SearchReading & ~Copyable>(
        _ room: RoomNid, _ type: String, in store: borrowing Store
    ) throws(StoreFailure) -> JSONView? {
        guard let raw = try store.query(DirectorySQL.rawStateByType, Parameters(room, type)).first else {
            return nil
        }
        return try? JSONDocument.parse(raw).root["content"]
    }

    /// An invited or knocked room's row from its stripped state.
    private static func strippedRow<Store: SearchReading & ~Copyable>(_ room: RoomNid, in store: borrowing Store) throws(StoreFailure)
        -> RoomDirectoryRow
    {
        guard let raw = try store.query(DirectorySQL.strippedInvite, room).first, let events = try? JSONDocument.parse(raw).root.elements()
        else {
            return RoomDirectoryRow(name: "", aliases: "", topic: "", members: "")
        }
        func content(_ type: String) -> JSONView? {
            events.first { (try? $0["type"]?.string()) == type && (try? $0["state_key"]?.string()) == "" }?["content"]
        }
        let description = RoomDescriptionText(
            name: content("m.room.name"), alias: content("m.room.canonical_alias"), topic: content("m.room.topic"))
        return RoomDirectoryRow(name: description.name, aliases: description.aliases, topic: description.topic, members: "")
    }
}

/// The searchable text of a room's name, alias and topic contents; a content its grammar refuses is empty.
private struct RoomDescriptionText {
    /// The name.
    let name: String
    /// The aliases, space-separated.
    let aliases: String
    /// The topic.
    let topic: String

    /// The text of the three contents.
    init(name: JSONView?, alias: JSONView?, topic: JSONView?) {
        self.name = name.flatMap { try? RoomNameContent(json: $0) }?.name ?? ""
        let canonical = alias.flatMap { try? CanonicalAliasContent(json: $0) }
        aliases = ([canonical?.alias].compactMap { $0 } + (canonical?.altAliases ?? [])).map(\.rawValue).joined(separator: " ")
        self.topic = topic.flatMap { try? RoomTopicContent(json: $0) }?.topic ?? ""
    }
}
