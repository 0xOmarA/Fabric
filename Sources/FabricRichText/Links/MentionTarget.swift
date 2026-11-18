package import FabricCore

/// What a pill points at: a user, a room, an event in a room, or the whole room through `@room`.
///
/// Parsed from matrix.to permalinks and `matrix:` URIs (spec appendices, "URIs") and from bare identifiers in
/// text; written back as matrix.to links by `HTMLSerializer`, so a parsed and a composed pill are equal.
package enum MentionTarget: Sendable, Hashable {
    /// A user.
    case user(UserId)
    /// A room by ID or alias, with the servers to route a join through.
    case room(RoomOrAlias, via: [ServerName])
    /// An event of a room (a permalink).
    case event(RoomOrAlias, EventId, via: [ServerName])
    /// `@room`: every member of the room.
    case roomNotification

    /// The text `@room` that names the whole room.
    package static let roomNotificationText = "@room"

    /// The matrix.to link of the target, or `nil` for `@room`, which is written as text.
    ///
    /// Identifiers are percent-encoded except for unreserved characters and `@ : ! $` (RFC 3986 allows them
    /// in a fragment), so `#` of an alias becomes `%23` as in the spec's examples.
    package var matrixToURL: String? {
        switch self {
        case .user(let user): MatrixPermalink.prefix + MatrixPermalink.encode(user.rawValue)
        case .room(let room, let via): MatrixPermalink.roomLink(room, via: via)
        case .event(let room, let event, let via): MatrixPermalink.eventLink(room: room, event: event, via: via)
        case .roomNotification: nil
        }
    }

    /// The target a link destination names, when it is a matrix.to permalink or a `matrix:` URI: the target-only view of
    /// `MatrixLink.parse`, which pills, `m.mentions` and the HTML round trip use.
    package static func fromLink(_ text: String) -> MentionTarget? {
        MatrixLink.parse(text)?.target
    }
}

/// What a `matrix:` URI asks the client to do with what it names (spec appendices, "Matrix URI scheme": `action`).
///
/// A URI without an action only identifies a resource. `join` is valid only on a URI that names a room (or an event of
/// a room, whose room is the subject) and `chat` only on one that names a user; on anything else the spec says the
/// action "has no meaning and is ignored", which `MatrixLink` does by dropping it.
package enum MatrixURIAction: String, Sendable, Hashable, CaseIterable {
    /// `action=join`: join the room, asking first when the user is not already in it.
    case join
    /// `action=chat`: open the existing direct chat with the user, or offer to start one.
    case chat

    /// Whether the action has a meaning for `target`.
    func applies(to target: MentionTarget) -> Bool {
        switch (self, target) {
        case (.join, .room), (.join, .event), (.chat, .user): true
        case (.join, .user), (.join, .roomNotification), (.chat, .room), (.chat, .event), (.chat, .roomNotification): false
        }
    }
}

/// A matrix.to permalink or `matrix:` URI as read: its target and, for a `matrix:` URI, the action it asks for where
/// that action applies (ES 1.7.4: the one parser of these forms).
///
/// matrix.to links have no `action` in the specification, so only `matrix:` URIs carry one. The initializer drops an
/// action that does not apply to the target, so a link never holds an intent the spec says to ignore.
///
/// ```swift
/// MatrixLink.parse("matrix:u/alice:example.org?action=chat")   // .user(@alice:example.org), action .chat
/// ```
package struct MatrixLink: Sendable, Hashable {
    /// What the link names.
    package let target: MentionTarget
    /// What it asks the client to do, when it asks for anything that applies.
    package let action: MatrixURIAction?

    /// A link to `target` asking for `action`, which is dropped when it does not apply to the target.
    package init(target: MentionTarget, action: MatrixURIAction?) {
        self.target = target
        self.action = action.flatMap { $0.applies(to: target) ? $0 : nil }
    }

    /// The link `text` is, when it is a matrix.to permalink or a `matrix:` URI that names a valid target.
    package static func parse(_ text: String) -> MatrixLink? {
        let trimmed = text.trimmingASCIIWhitespace()
        let bytes = Array(trimmed.utf8)
        if HTMLBytes.hasCaseInsensitivePrefix(bytes, MatrixPermalink.prefixBytes) {
            return MatrixPermalink.parseMatrixTo(bytes[MatrixPermalink.prefixBytes.count...]).map { MatrixLink(target: $0, action: nil) }
        }
        if HTMLBytes.hasCaseInsensitivePrefix(bytes, MatrixPermalink.schemePrefixBytes) {
            return MatrixPermalink.parseMatrixURI(bytes[MatrixPermalink.schemePrefixBytes.count...])
        }
        return nil
    }

    /// The `matrix:` URI of the link (`u`, `r`, `roomid` and `e` path pairs, then `via` and `action`), or `nil` for
    /// `@room`, which has no URI. A link with an action is written this way, since matrix.to cannot carry the action.
    package var matrixURI: String? {
        let path: String
        let via: [ServerName]
        switch target {
        case .user(let user):
            path = "u/" + MatrixPermalink.encode(String(user.rawValue.dropFirst()))
            via = []
        case .room(let room, let servers):
            path = Self.roomPath(room)
            via = servers
        case .event(let room, let event, let servers):
            path = Self.roomPath(room) + "/e/" + MatrixPermalink.encode(String(event.rawValue.dropFirst()))
            via = servers
        case .roomNotification:
            return nil
        }
        let items = via.map { "via=" + MatrixPermalink.encode($0.rawValue) } + (action.map { ["action=" + $0.rawValue] } ?? [])
        return "matrix:" + path + (items.isEmpty ? "" : "?" + items.joined(separator: "&"))
    }

    /// The `r/` or `roomid/` pair of a room.
    private static func roomPath(_ room: RoomOrAlias) -> String {
        switch room {
        case .alias(let alias): "r/" + MatrixPermalink.encode(String(alias.rawValue.dropFirst()))
        case .id(let id): "roomid/" + MatrixPermalink.encode(String(id.rawValue.dropFirst()))
        }
    }
}

/// A room named by its ID or by an alias.
package enum RoomOrAlias: Sendable, Hashable {
    /// `!room:server` or an opaque v12 room ID.
    case id(RoomId)
    /// `#alias:server`.
    case alias(RoomAlias)

    /// The identifier text with its sigil.
    package var rawValue: String {
        switch self {
        case .id(let room): room.rawValue
        case .alias(let alias): alias.rawValue
        }
    }
}

/// Parsing and writing of matrix.to permalinks and `matrix:` URIs.
enum MatrixPermalink {
    /// The start of every matrix.to permalink.
    static let prefix = "https://matrix.to/#/"
    /// `prefix` as bytes.
    static let prefixBytes = Array(prefix.utf8)
    /// The start of a `matrix:` URI.
    static let schemePrefixBytes = Array("matrix:".utf8)

    /// The target of the part of a matrix.to link after `#/`: an identifier, an optional event ID and an
    /// optional `?via=` query, each segment percent-decoded after splitting on `/`.
    static func parseMatrixTo(_ rest: ArraySlice<UInt8>) -> MentionTarget? {
        let path = rest.prefix { $0 != UInt8(ascii: "?") }
        let via = servers(inQuery: rest.dropFirst(path.count + 1))
        let segments = path.split(separator: UInt8(ascii: "/"), omittingEmptySubsequences: false).map(percentDecoded)
        guard let identifier = segments.first else {
            return nil
        }
        let event: EventId?
        switch segments.dropFirst().first {
        case nil, ""?:
            event = nil
        case let segment?:
            // A link that names an event Fabric would not write a link for names nothing: never the room alone, which
            // would open somewhere the link did not point.
            guard let named = try? EventId(segment), LinkableIdentifier.accepts(named) else {
                return nil
            }
            event = named
        }
        return target(identifier: identifier, event: event, via: via)
    }

    /// The target of the part of a `matrix:` URI after the scheme: an optional `//authority/`, then `type/id`
    /// pairs (`u`, `r`, `roomid`, `e`, and the legacy `user`, `room`, `event`), then a query.
    static func parseMatrixURI(_ rest: ArraySlice<UInt8>) -> MatrixLink? {
        let withoutFragment = rest.prefix { $0 != UInt8(ascii: "#") }
        let path = withoutFragment.prefix { $0 != UInt8(ascii: "?") }
        let query = withoutFragment.dropFirst(path.count + 1)
        let via = servers(inQuery: query)
        let hierarchy =
            path.starts(with: Array("//".utf8))
            ? path.dropFirst(2).drop(while: { $0 != UInt8(ascii: "/") }).dropFirst() : path
        let segments = hierarchy.split(separator: UInt8(ascii: "/"), omittingEmptySubsequences: false).map(percentDecoded)
        let pairs = stride(from: 0, to: segments.count - 1, by: 2).map { PathPair(type: segments[$0], id: segments[$0 + 1]) }
        guard segments.count >= 2, segments.count.isMultiple(of: 2), let first = pairs.first else {
            return nil
        }
        var event: EventId?
        if let pair = pairs.dropFirst().first, pair.type == "e" || pair.type == "event" {
            // As in a matrix.to link: an event outside the identifier grammar makes the whole URI name nothing.
            guard let named = try? EventId("$" + pair.id), LinkableIdentifier.accepts(named) else {
                return nil
            }
            event = named
        }
        let sigil: String? =
            switch first.type {
            case "u", "user": "@"
            case "r", "room": "#"
            case "roomid": "!"
            default: nil
            }
        guard let sigil, let target = target(identifier: sigil + first.id, event: event, via: via) else {
            return nil
        }
        return MatrixLink(target: target, action: action(inQuery: query))
    }

    /// The `action` of a `matrix:` URI's query: one `action=` item with a value the spec defines, written exactly as it
    /// spells it. An unknown, empty or differently cased value, or a repeated key, is a custom query item the client
    /// ignores (spec appendices: `action = "action=" ( "join" / "chat" )`), never a reason to refuse the URI.
    private static func action(inQuery query: ArraySlice<UInt8>) -> MatrixURIAction? {
        let values = query.split(separator: UInt8(ascii: "&")).compactMap { item -> String? in
            item.starts(with: Array("action=".utf8)) ? String(decoding: item.dropFirst(7), as: UTF8.self) : nil
        }
        guard values.count == 1, let value = values.first else {
            return nil
        }
        return MatrixURIAction(rawValue: value)
    }

    /// One `type/id` pair of a `matrix:` URI path.
    private struct PathPair {
        /// The type qualifier.
        let type: String
        /// The identifier without its sigil.
        let id: String
    }

    /// The target of a decoded identifier with an optional event; a room ID or alias outside the identifier grammar
    /// (`LinkableIdentifier`) names nothing.
    private static func target(identifier: String, event: EventId?, via: [ServerName]) -> MentionTarget? {
        switch identifier.first {
        case "@": (try? UserId(identifier)).map(MentionTarget.user)
        case "#": (try? RoomAlias(identifier)).flatMap { LinkableIdentifier.accepts($0) ? room(.alias($0), event: event, via: via) : nil }
        case "!": (try? RoomId(identifier)).flatMap { LinkableIdentifier.accepts($0) ? room(.id($0), event: event, via: via) : nil }
        default: nil
        }
    }

    /// A room or event target.
    private static func room(_ room: RoomOrAlias, event: EventId?, via: [ServerName]) -> MentionTarget {
        event.map { .event(room, $0, via: via) } ?? .room(room, via: via)
    }

    /// The valid server names of the `via=` parameters of a query.
    private static func servers(inQuery query: ArraySlice<UInt8>) -> [ServerName] {
        query.split(separator: UInt8(ascii: "&")).compactMap { item in
            guard item.starts(with: Array("via=".utf8)) else {
                return nil
            }
            return try? ServerName(percentDecoded(item.dropFirst(4)))
        }
    }

    /// The text of percent-encoded bytes; a `%` not followed by two hexadecimal digits stays as written.
    static func percentDecoded(_ bytes: ArraySlice<UInt8>) -> String {
        var decoded: [UInt8] = []
        decoded.reserveCapacity(bytes.count)
        var index = bytes.startIndex
        while index < bytes.endIndex {
            let byte = bytes[index]
            if byte == UInt8(ascii: "%"), bytes.distance(from: index, to: bytes.endIndex) >= 3,
                let high = HTMLBytes.hexValue(bytes[index + 1]), let low = HTMLBytes.hexValue(bytes[index + 2])
            {
                decoded.append(high << 4 | low)
                index += 3
            } else {
                decoded.append(byte)
                index += 1
            }
        }
        return String(decoding: decoded, as: UTF8.self)
    }

    /// `text` percent-encoded for a matrix.to fragment segment.
    static func encode(_ text: String) -> String {
        let kept = Array("-._~@:!$".utf8)
        let bytes = text.utf8.flatMap { byte -> [UInt8] in
            HTMLBytes.isASCIIAlphanumeric(byte) || kept.contains(byte)
                ? [byte] : [UInt8(ascii: "%"), HTMLBytes.upperHexDigit(byte >> 4), HTMLBytes.upperHexDigit(byte & 0x0F)]
        }
        return String(decoding: bytes, as: UTF8.self)
    }

    /// The matrix.to link of `room`, routed through `via`.
    static func roomLink(_ room: RoomOrAlias, via: [ServerName]) -> String {
        prefix + encode(room.rawValue) + query(via)
    }

    /// The matrix.to permalink of `event` in `room`, routed through `via`.
    static func eventLink(room: RoomOrAlias, event: EventId, via: [ServerName]) -> String {
        prefix + encode(room.rawValue) + "/" + encode(event.rawValue) + query(via)
    }

    /// The `?via=a&via=b` query of `servers`, empty when there are none.
    static func query(_ servers: [ServerName]) -> String {
        servers.isEmpty ? "" : "?" + servers.map { "via=" + encode($0.rawValue) }.joined(separator: "&")
    }
}
