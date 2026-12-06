internal import FabricCore
internal import FabricJSON
internal import FabricStore
internal import FabricSync
internal import Foundation

/// The rooms behind the room aliases a page's messages link to, read with the page from the store's canonical-alias
/// state (`KnownRoomAddresses`), with no request to the server, so an alias pill of a room this Mac knows reads its
/// name as Slack's room link does; an alias no room or more than one room publishes is left out and its pill keeps the
/// alias.
nonisolated enum MentionedRooms {
    /// The aliases one page resolves at most.
    static let limit = 16

    /// The room each alias `events` link to stands for, when exactly one stored room publishes it.
    static func rooms(in events: [SourceEvent], snapshot: borrowing ReadTransaction) throws(StoreFailure) -> [RoomAlias: RoomId] {
        var aliases: [RoomAlias] = []
        for event in events {
            for alias in MentionedPeople.contents(of: event).flatMap(aliases(inContent:)) where !aliases.contains(alias) {
                aliases.append(alias)
            }
            if aliases.count >= limit {
                break
            }
        }
        guard !aliases.isEmpty else {
            return [:]
        }
        return try KnownRoomAddresses.rooms(publishingAny: Set(aliases.prefix(limit)), in: snapshot).compactMapValues { rooms in
            rooms.count == 1 ? rooms.first : nil
        }
    }

    /// The aliases the room links of one content's `formatted_body` name, and of its `m.new_content`.
    static func aliases(inContent bytes: [UInt8]) -> [RoomAlias] {
        guard let root = try? JSONDocument.parse(bytes).root else {
            return []
        }
        return [root, root["m.new_content"]].compactMap { $0 }.flatMap { content in
            (try? content["formatted_body"]?.string()).map(linkedAliases(in:)) ?? []
        }
    }

    /// The aliases the room links of `html` name: `https://matrix.to/#/` or `matrix:r/` followed by an alias,
    /// percent-encoded or not, up to the end of the link's address.
    static func linkedAliases(in html: String) -> [RoomAlias] {
        var found: [RoomAlias] = []
        for prefix in ["matrix.to/#/", "matrix:r/"] {
            var rest = html[...]
            while let range = rest.range(of: prefix) {
                rest = rest[range.upperBound...]
                let address = rest.prefix { !"\"'<> ?/\\&".contains($0) }
                let decoded = String(address).removingPercentEncoding ?? String(address)
                let text = prefix == "matrix:r/" ? "#" + decoded : decoded
                if text.hasPrefix("#"), let alias = try? RoomAlias(text) {
                    found.append(alias)
                }
            }
        }
        return found
    }
}
