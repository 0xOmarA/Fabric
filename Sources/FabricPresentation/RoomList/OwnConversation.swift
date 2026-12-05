package import FabricCore
package import FabricStore
package import FabricSync
package import Foundation

/// The account's own conversation (a direct room that only ever held the account, `ConversationFaces`), which Slack
/// names by the account's name with "(you)" after it in the DMs list.
nonisolated package enum OwnConversation {
    /// The account's name in `room`, its user ID while the room names nobody.
    package static func name(of own: UserId, in room: RoomId, snapshot: borrowing ReadTransaction) throws(StoreFailure) -> UserText {
        switch try RoomSummaryRead.memberName(of: own, in: room, snapshot: snapshot) {
        case .named(let name): name
        case .notNamed: UserText(own.rawValue)
        }
    }
}

/// A DMs row's title: a group direct conversation with no name of its own lists its people by name, comma separated,
/// as Slack's DMs page does; any other room keeps `RoomTitle`'s.
nonisolated package enum DirectGroupTitle {
    /// The title of `name`, listing a direct group's people when `direct` (the DMs page).
    package static func title(_ name: RoomDisplayName, locale: Locale, direct: Bool) -> RoomTitle {
        guard direct, case .heroes(let names, others: 0) = name, names.count > 1 else {
            return RoomTitle(name, locale: locale)
        }
        let shown = names.map { $0.revealForDisplay() }.sorted { $0.compare($1, options: [.caseInsensitive], locale: locale) == .orderedAscending }
        return .plain(UserText(shown.joined(separator: ", ")))
    }
}
