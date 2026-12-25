internal import Foundation
internal import FabricCore
internal import FabricAccount
internal import FabricAPI
package import FabricPresentation
package import FabricProtocol
internal import FabricRichText
internal import FabricRuntime

/// The glyph a join rule wears (DESIGN.md 2.8): `number` for a public room (and for a chunk without a rule, which the
/// spec reads as public), `lock` for every other rule.
nonisolated package enum JoinRuleGlyph {
    package static func of(_ rule: JoinRule?) -> SymbolName {
        switch rule {
        case nil, .public?: .number
        case .knock?, .invite?, .private?, .restricted?, .knockRestricted?, .unknown?: .lock
        }
    }
}

/// What the address band's field names (3.16.1): a room alias, a room ID, or a matrix.to or `matrix:` link to a room or
/// one of its events, parsed by FabricRichText's one parser of those forms (ES 1.7.4); nil for anything else (a user, a
/// web link, a name).
nonisolated package enum DirectoryAddress {
    /// The room `text` names, with the link's servers and intent.
    package static func link(_ text: String) -> RoomLink? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let alias = try? RoomAlias(trimmed) {
            return RoomLink(room: .alias(alias), event: nil, via: [], intent: .open)
        }
        if let room = try? RoomId(trimmed) {
            return RoomLink(room: .room(room), event: nil, via: [], intent: .open)
        }
        guard let link = MatrixLink.parse(trimmed) else {
            return nil
        }
        switch link.target {
        case .room(let room, let via):
            return RoomLink(room: Self.room(room), event: nil, via: via, intent: link.action == .join ? .join : .open)
        case .event(let room, let event, let via):
            return RoomLink(room: Self.room(room), event: event, via: via, intent: .open)
        case .user, .roomNotification:
            return nil
        }
    }

    /// FabricRichText's room reference as FabricAPI's.
    private static func room(_ room: FabricRichText.RoomOrAlias) -> FabricAPI.RoomOrAlias {
        switch room {
        case .id(let id): .room(id)
        case .alias(let alias): .alias(alias)
        }
    }
}

extension DirectoryOffer {
    /// The caption of line 3, nil where the outcome has none.
    package var caption: String? {
        switch self {
        case .joinQueued: FormsCopy.joinQueued
        case .requestSent: FormsCopy.requestSent
        case .requestNotAccepted: FormsCopy.requestNotAccepted
        case .needsInvitation: FormsCopy.needsInvitation
        case .needsFullAccount(.knock): FormsCopy.guestsCantAsk
        case .needsFullAccount(let action): GuestCopy.needsFullAccount(action)
        case .guestsNotAllowed: FormsCopy.guestsNotAllowed
        case .banned: FormsCopy.banned
        case .join, .askToJoin, .joined: nil
        }
    }
}
