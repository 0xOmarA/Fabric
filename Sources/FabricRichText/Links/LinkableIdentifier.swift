package import FabricCore

/// The identifiers a link may carry, written or read (the owner's rule of 2026-11-17: a link is something a person pastes
/// and a program follows, so Fabric never makes one from, or reads one as, bytes it would not accept as an identifier).
///
/// The identifier types hold what servers send leniently: `RoomId` and `EventId` check only the sigil, 255 bytes and NUL,
/// and an alias's localpart may hold any scalar but `:` and NUL. A link takes only the strict shape:
/// - a room ID or an event ID: its sigil, then one or more printable ASCII characters (`!` to `~`), at most 255 bytes,
///   so no space, newline, control character or non-ASCII scalar (the spec's opaque identifiers and the historical
///   `localpart:server` forms are all printable ASCII);
/// - an alias: at most 255 bytes, and no control, format (bidirectional overrides, zero-width characters), separator or
///   whitespace scalar; its server name is held to its grammar by `ServerName`, as every `via` server is.
///
/// `Permalink.event` writes no link for an event or room outside this shape, and `MatrixLink.parse` reads no target from
/// a link that names one, so a link Fabric hands out always reads back, and a link Fabric is handed never names
/// something it would refuse to write.
///
/// ```swift
/// guard LinkableIdentifier.accepts(event), LinkableIdentifier.accepts(room) else { return nil }
/// ```
package enum LinkableIdentifier {
    /// Whether `room` may stand in a link.
    package static func accepts(_ room: RoomId) -> Bool {
        opaque(room.rawValue)
    }

    /// Whether `event` may stand in a link.
    package static func accepts(_ event: EventId) -> Bool {
        opaque(event.rawValue)
    }

    /// Whether `alias` may stand in a link.
    package static func accepts(_ alias: RoomAlias) -> Bool {
        alias.rawValue.utf8.count <= identifierBytes && alias.rawValue.unicodeScalars.allSatisfy(Self.visible)
    }

    /// Whether `room`, by ID or alias, may stand in a link.
    package static func accepts(_ room: RoomOrAlias) -> Bool {
        switch room {
        case .id(let id): accepts(id)
        case .alias(let alias): accepts(alias)
        }
    }

    /// The byte limit of an identifier in a link, the spec's.
    static let identifierBytes = 255

    /// A sigil and one or more printable ASCII bytes, at most 255 bytes in all.
    private static func opaque(_ text: String) -> Bool {
        let bytes = text.utf8
        return bytes.count >= 2 && bytes.count <= identifierBytes && bytes.dropFirst().allSatisfy { (0x21...0x7E).contains($0) }
    }

    /// A scalar a person sees as itself: not a control, format, separator, surrogate, private-use or unassigned scalar,
    /// and not whitespace.
    private static func visible(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.properties.generalCategory {
        case .control, .format, .lineSeparator, .paragraphSeparator, .spaceSeparator, .surrogate, .privateUse, .unassigned: false
        default: !scalar.properties.isWhitespace
        }
    }
}
