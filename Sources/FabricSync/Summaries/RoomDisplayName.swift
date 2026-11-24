package import FabricCore
internal import FabricJSON
package import FabricStore

/// A room's display name before localisation (DC 10.2).
///
/// `RoomNaming.displayName` produces it for every surface (list, header, notifications, search, Spotlight);
/// presentation and PN's notification builder localise it, so no user-facing formatting happens below
/// FabricPresentation (backbone 8.6). The summary projection stores it in `room_summary.display_name` through
/// `EncodedRoomDisplayName`, and repositories hand the decoded value to presentation.
package enum RoomDisplayName: Sendable, Equatable {
    /// A non-empty `m.room.name`.
    case named(UserText)
    /// The canonical alias.
    case alias(RoomAlias)
    /// Up to five heroes' names, each alone (`PersonName`), and the count of further members.
    case heroes([UserText], others: Int)
    /// No other members; names of members who left.
    case empty(formerMembers: [UserText])
    /// An invite: the inviter's name.
    case invitedBy(UserText)
    /// Nothing else is known.
    case roomId(RoomId)

    /// Which rule of DC 10.2 produced the name, stored as `room_summary.name_source` so a heroes-derived
    /// name while a name event exists can be detected as an anomaly (S5).
    package var source: NameSource {
        switch self {
        case .named: .name
        case .alias: .canonicalAlias
        case .heroes: .heroes
        case .empty: .emptyWas
        case .invitedBy: .inviter
        case .roomId: .roomId
        }
    }
}

/// Decoding the stored form of a display name.
extension EncodedRoomDisplayName {
    /// The display name the summary projection encoded; bytes it cannot read are `corruptRow` at
    /// `room_summary.display_name`, never a fallback name, because the projection only writes what it can read
    /// back (DC 2.2).
    package func decoded() throws(StoreFailure) -> RoomDisplayName {
        guard let resolved = ResolvedRoomName(encoded: bytes) else {
            throw .corruptRow(RowLocation(module: .sync, column: "room_summary.display_name", defect: .undecodableJSON))
        }
        return resolved.displayName
    }
}

/// A display name as the summary projection computes it: the same cases as `RoomDisplayName`, holding the
/// texts as read from state, so the projection can encode, compare and digest it without unwrapping user
/// text (lint L5); `displayName` wraps the texts for consumers.
///
/// The stored encoding is a one-member JSON object whose key names the case, for example
/// `{"heroes":["Alice","Bob"],"others":3}`; it is append-only like a persisted code.
enum ResolvedRoomName: Sendable, Hashable {
    /// `RoomDisplayName.named`.
    case named(String)
    /// `RoomDisplayName.alias`.
    case alias(RoomAlias)
    /// `RoomDisplayName.heroes`.
    case heroes([String], others: Int)
    /// `RoomDisplayName.empty`.
    case empty(formerMembers: [String])
    /// `RoomDisplayName.invitedBy`.
    case invitedBy(String)
    /// `RoomDisplayName.roomId`.
    case roomId(RoomId)

    /// The value consumers receive: a person a name lists is named alone (`PersonName`), also in a name stored with a
    /// member's disambiguated name before that rule, so no title carries a user ID after a name.
    var displayName: RoomDisplayName {
        switch self {
        case .named(let name): .named(UserText(name))
        case .alias(let alias): .alias(alias)
        case .heroes(let names, let others): .heroes(names.map { UserText(PersonName.alone($0)) }, others: others)
        case .empty(let former): .empty(formerMembers: former.map { UserText(PersonName.alone($0)) })
        case .invitedBy(let inviter): .invitedBy(UserText(inviter))
        case .roomId(let room): .roomId(room)
        }
    }

    /// The rule that produced the name.
    var source: NameSource { displayName.source }

    /// The bytes stored in `room_summary.display_name`.
    var encoded: EncodedRoomDisplayName {
        let value: JSONValue =
            switch self {
            case .named(let name): ["named": .string(name)]
            case .alias(let alias): ["alias": .string(alias.rawValue)]
            case .heroes(let names, let others):
                ["heroes": .array(names.map(JSONValue.string)), "others": .number(JSONNumber(Int64(others)))]
            case .empty(let former): ["empty": .array(former.map(JSONValue.string))]
            case .invitedBy(let inviter): ["invitedBy": .string(inviter)]
            case .roomId(let room): ["roomId": .string(room.rawValue)]
            }
        return EncodedRoomDisplayName(bytes: value.encoded())
    }

    /// Reads stored bytes; nil when they are not an encoding this build writes.
    init?(encoded bytes: [UInt8]) {
        guard let root = try? JSONDocument.parse(bytes).root, root.kind == .object else {
            return nil
        }
        if let name = try? root.member("named").string() {
            self = .named(name)
        } else if let alias = try? root.decode(RoomAlias.self, at: "alias") {
            self = .alias(alias)
        } else if let names = Self.strings(root["heroes"]), let others = try? root.member("others").int64(), others >= 0 {
            self = .heroes(names, others: Int(others))
        } else if let former = Self.strings(root["empty"]) {
            self = .empty(formerMembers: former)
        } else if let inviter = try? root.member("invitedBy").string() {
            self = .invitedBy(inviter)
        } else if let room = try? root.decode(RoomId.self, at: "roomId") {
            self = .roomId(room)
        } else {
            return nil
        }
    }

    /// The strings of a JSON array, nil when `view` is not an array of strings.
    private static func strings(_ view: JSONView?) -> [String]? {
        guard let elements = try? view?.elements() else {
            return nil
        }
        let strings = elements.compactMap { try? $0.string() }
        return strings.count == elements.count ? strings : nil
    }
}
