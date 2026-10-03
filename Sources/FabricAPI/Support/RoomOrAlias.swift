package import FabricCore

/// A room reference that is either a room ID or an alias: the `{roomIdOrAlias}` of join, knock and room
/// summary.
package enum RoomOrAlias: Sendable, Hashable {
    /// A room ID (`!opaque`).
    case room(RoomId)
    /// A room alias (`#alias:server`).
    case alias(RoomAlias)

    /// Classifies `text` by its sigil and validates it against that identifier's grammar.
    package init(_ text: String) throws(IdentifierError) {
        if text.hasPrefix("#") {
            self = .alias(try RoomAlias(text))
        } else {
            self = .room(try RoomId(text))
        }
    }

    /// The identifier text.
    package var rawValue: String {
        switch self {
        case .room(let id): id.rawValue
        case .alias(let alias): alias.rawValue
        }
    }
}
