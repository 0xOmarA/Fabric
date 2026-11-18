package import FabricCore

/// The one writer of the links Fabric hands out (Copy Link on a message, Copy Link to Conversation on a room, any
/// Share action): matrix.to permalinks with every component percent-encoded (spec appendices, "matrix.to navigation":
/// "The components of the matrix.to URI MUST be percent-encoded as per RFC 3986") and the routing servers of
/// `PermalinkServers` as `via` parameters ("Routing").
///
/// Version 3 and later event IDs are Base64 and may hold `/` and `+`, so they are encoded too; `MentionTarget.fromLink`
/// reads every link written here back as the same room, event and servers. An event link names the room by its ID,
/// because an alias can move to another room. An event or room whose ID a server chose outside the identifier grammar
/// (a newline, a control character, a non-ASCII scalar, more than 255 bytes: `LinkableIdentifier`) has no link at all:
/// the window offers no Copy Link for it and a program's result carries none.
///
/// ```swift
/// if let link = Permalink.event(event, in: room, via: servers) { pasteboard.setString(link, forType: .string) }
/// ```
package enum Permalink {
    /// The permalink of `event` in `room`, routed through `via`; `nil` when either ID is not one a link may carry.
    package static func event(_ event: EventId, in room: RoomId, via: [ServerName]) -> String? {
        guard linkable(event, in: room) else {
            return nil
        }
        return MatrixPermalink.eventLink(room: .id(room), event: event, via: via)
    }

    /// Whether `event` in `room` has a link: both IDs are ones a link may carry (`LinkableIdentifier`).
    package static func linkable(_ event: EventId, in room: RoomId) -> Bool {
        LinkableIdentifier.accepts(event) && LinkableIdentifier.accepts(room)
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
