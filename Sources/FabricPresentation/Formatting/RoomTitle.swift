package import FabricCore
package import FabricSync
package import Foundation

/// A room's title as the list, the header and search show it: DC's `RoomDisplayName` localised (DC 10.2;
/// backbone 8.6, 8.6's rule that user-facing formatting happens only in FabricPresentation and FabricUI).
///
/// Names that are user text or identifiers render as they are, and a list of heroes with no further members is
/// joined by the locale's list format. The remaining forms need a sentence of Fabric's own ("Alice, Bob and 3
/// others", "Empty room (was Alice)", "Invitation from Alice"); they stay structured as a `RoomTitleSentence`
/// until FabricStrings carries their keys, so no English text is written here and a translation can never be
/// bypassed.
nonisolated package enum RoomTitle: Sendable, Hashable {
    /// The title is this text.
    case plain(UserText)
    /// The title is a sentence of Fabric's strings with these arguments.
    case sentence(RoomTitleSentence)

    /// The title of `name` in `locale`.
    package init(_ name: RoomDisplayName, locale: Locale) {
        switch name {
        case .named(let text):
            self = .plain(text)
        case .alias(let alias):
            self = .plain(UserText(alias.rawValue))
        case .heroes(let names, others: 0) where !names.isEmpty:
            self = .plain(UserText(names.map { $0.revealForDisplay() }.formatted(.list(type: .and).locale(locale))))
        case .heroes(let names, let others):
            self = .sentence(.heroesAndOthers(names, others: others))
        case .empty(let former):
            self = .sentence(.emptyRoom(formerMembers: former))
        case .invitedBy(let inviter):
            self = .sentence(.invitation(from: inviter))
        case .roomId:
            // Never a room ID where a person reads (the owner's report of 2026-11-24): "Unnamed conversation".
            self = .sentence(.unnamed)
        }
    }
}

/// A title that needs one of Fabric's sentences.
nonisolated package enum RoomTitleSentence: Sendable, Hashable {
    /// "names and N others" (N may be zero when the server named no hero).
    case heroesAndOthers([UserText], others: Int)
    /// "Empty room", or "Empty room (was names)".
    case emptyRoom(formerMembers: [UserText])
    /// "Invitation from inviter".
    case invitation(from: UserText)
    /// "Unnamed conversation": no name, address or people to name it by.
    case unnamed
}
