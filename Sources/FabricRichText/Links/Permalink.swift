package import FabricCore

/// The one writer of the links Fabric hands out (Copy Link on a message, Copy Link to Conversation on a room, any
/// Share action): matrix.to permalinks with every component percent-encoded (spec appendices, "matrix.to navigation":
/// "The components of the matrix.to URI MUST be percent-encoded as per RFC 3986") and the routing servers of
/// `PermalinkServers` as `via` parameters ("Routing").
///
/// Version 3 and later event IDs are Base64 and may hold `/` and `+`, so they are encoded too; `MentionTarget.fromLink`
/// reads every link written here back as the same room, event and servers. An event link names the room by its ID,
/// because an alias can move to another room.
///
/// ```swift
/// pasteboard.setString(Permalink.event(event, in: room, via: servers), forType: .string)
/// ```
package enum Permalink {
    /// The permalink of `event` in `room`, routed through `via`.
    package static func event(_ event: EventId, in room: RoomId, via: [ServerName]) -> String {
        MatrixPermalink.eventLink(room: .id(room), event: event, via: via)
    }

    /// The link of `room`: its canonical alias when it has one, which routes by itself and needs no `via`; otherwise
    /// its ID routed through `via`.
    package static func room(_ room: RoomId, canonicalAlias: RoomAlias?, via: [ServerName]) -> String {
        guard let canonicalAlias else {
            return MatrixPermalink.roomLink(.id(room), via: via)
        }
        return MatrixPermalink.roomLink(.alias(canonicalAlias), via: [])
    }
}
