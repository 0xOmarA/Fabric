package import FabricCore
internal import FabricProtocol
package import FabricSync
package import Foundation

/// One room of a public directory as the directory list shows it (ES 1.8.1, `list_public_rooms.yaml`).
///
/// ```swift
/// let rows = page.rooms.map { PublicRoomRow($0, locale: .current) }
/// ```
nonisolated package struct PublicRoomRow: Sendable, Equatable {
    /// The room.
    package let id: RoomId
    /// Its title: the name, else the canonical address, else "Unnamed conversation" (never the room ID).
    package let title: RoomTitle
    /// Its topic, when it has one.
    package let topic: UserText?
    /// How many members are joined.
    package let joinedMembers: Int64
    /// What kind of room it is.
    package let kind: PublicRoomKind
    /// Whether the list can offer a preview before joining.
    package let previewable: Bool
    /// The address the row can be opened by, when it has one.
    package let alias: RoomAlias?

    /// The row of a directory room, titled in `locale`.
    package init(_ room: PublicRoom, locale: Locale) {
        id = room.id
        let display: RoomDisplayName
        if let name = room.name, !name.revealForDisplay().isEmpty {
            display = .named(name)
        } else if let alias = room.alias {
            display = .alias(alias)
        } else {
            display = .roomId(room.id)
        }
        title = RoomTitle(display, locale: locale)
        topic = room.topic.flatMap { $0.revealForDisplay().isEmpty ? nil : $0 }
        joinedMembers = room.joinedMembers
        kind = PublicRoomKind(roomType: room.roomType)
        previewable = room.worldReadable
        alias = room.alias
    }
}

/// What kind of room a directory lists.
nonisolated package enum PublicRoomKind: Sendable, Equatable {
    /// An ordinary room.
    case room
    /// A space (`m.space`), which the directory opens as a space explorer.
    case space
    /// A room type this build does not know, as the server wrote it.
    case other(String)

    /// The kind a `room_type` states; no type is an ordinary room.
    init(roomType: String?) {
        switch roomType {
        case nil: self = .room
        case "m.space"?: self = .space
        case let other?: self = .other(other)
        }
    }
}

/// The server field of the directory browser: what the user typed, as a server name.
///
/// People paste whatever they have: `matrix.org`, `https://matrix.org/`, `matrix.org:8448`,
/// `#alias:matrix.org`. The field accepts a bare server name, with a scheme and a trailing slash or path dropped,
/// and refuses anything that is not one, so a typo never reaches the network as a request for a strange host. The
/// text keeps its case, because server names are case-sensitive (`server` of `GET /publicRooms`).
nonisolated package enum DirectoryServerInput: Sendable, Equatable {
    /// The user's own homeserver (the field is empty).
    case ownServer
    /// This server.
    case server(ServerName)
    /// The text is not a server name.
    case invalid

    /// Reads the field's text.
    package init(_ text: String) {
        var rest = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if rest.isEmpty {
            self = .ownServer
            return
        }
        for scheme in ["https://", "http://"] where rest.lowercased().hasPrefix(scheme) {
            rest = String(rest.dropFirst(scheme.count))
        }
        if let slash = rest.firstIndex(of: "/") {
            rest = String(rest[..<slash])
        }
        guard !rest.isEmpty, let name = try? ServerName(rest) else {
            self = .invalid
            return
        }
        self = .server(name)
    }
}
