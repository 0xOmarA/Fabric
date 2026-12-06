internal import AppKit
internal import FabricComponents
internal import FabricCore
internal import FabricPresentation
internal import FabricStore
internal import FabricStrings
internal import FabricSync
internal import FabricUI

/// Slack's History card: the title bar's clock after Forward opens a card of the conversations the window showed, the
/// one shown last first (`NavigationHistory.recent`), each with its picture or its room's mark; choosing one opens it.
extension MainWindowController {
    /// The most conversations the card lists.
    static let historyCardRows = 20
    /// The card's width, Slack's History menu's.
    static let historyCardWidth: CGFloat = 360
    /// How far the card's leading edge stands before the clock's.
    static let historyCardLead: CGFloat = 18
    /// How far the card's top rises over the clock's foot.
    static let historyCardRise: CGFloat = 2
    /// A recent conversation's picture.
    static let historyCardPicture: CGFloat = 20
    /// A room's mark in the card.
    static let historyCardGlyph: CGFloat = 18

    /// Points the toolbar's History button at the card.
    func connectHistoryButton() {
        toolbar.band.historyMenu.target = self
        toolbar.band.historyMenu.action = #selector(showHistoryCard(_:))
    }

    /// Keeps how `room` was listed when the window shows it, so the card names it while the list's filter hides it.
    func noteRecentItem(_ room: RoomId) {
        guard let session, let item = session.listModel.content.items.first(where: { $0.id == room }) else { return }
        recentItems[room] = item
        guard case .group = item.face, recentGroupTitles[room] == nil else { return }
        let readers = session.surface.readers
        let locale = parts.locale
        tasks.spawn { [weak self] in
            let title = await Self.groupTitle(of: room, readers: readers, locale: locale)
            if let title {
                self?.recentGroupTitles[room] = title
            }
        }
    }

    /// The DMs page's name of the group conversation `room` (`DirectGroupTitle`), nil when the store cannot say.
    nonisolated static func groupTitle(of room: RoomId, readers: ReaderPool, locale: Locale) async -> String? {
        let name = try? await readers.read { snapshot throws(StoreFailure) -> RoomDisplayName? in
            if case .summarised(let summary) = try RoomSummaryRead.summary(of: room, in: snapshot) {
                return summary.displayName
            }
            return nil
        }.value
        guard let name else { return nil }
        return RoomListText.title(DirectGroupTitle.title(name, locale: locale, direct: true), locale: locale)
    }

    /// Opens the History card under the clock, or closes it when it shows.
    @objc func showHistoryCard(_ sender: Any?) {
        guard let session else { return }
        if let shown = MenuCard.showing(in: window), shown.isShown {
            shown.close(.cancelled)
            return
        }
        let listed = Dictionary(session.listModel.content.items.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let menu = NSMenu()
        menu.addItem(MenuCard.headingItem(L10n.historyCardRecent()))
        for room in history.recent.prefix(Self.historyCardRows) {
            guard let item = listed[room] ?? recentItems[room] else { continue }
            menu.addItem(historyCardItem(of: item, avatars: session.avatars))
        }
        // The clock is in the title bar, outside the window's content, where the card shows: it opens at the clock's corner.
        let button = toolbar.band.historyMenu
        guard let content = window?.contentView else { return }
        let frame = button.convert(button.bounds, to: nil)
        let corner = NSPoint(x: frame.minX - Self.historyCardLead, y: frame.minY + Self.historyCardRise)
        MenuCard.show(menu, from: content, placement: .fromTitleBar(corner), least: Self.historyCardWidth)
    }

    /// The card's row of `item`: its name as the list writes it, the account's own conversation with "(you)", and the
    /// person's or group's photo as the sidebar shows it (its default avatar until it arrives or with none), or a room's
    /// # or lock.
    private func historyCardItem(of item: RoomListItem, avatars: any RoomAvatarImages) -> NSMenuItem {
        let title = historyCardTitle(of: item)
        let name = item.ownConversation ? title + " " + L10n.listRowYou() : title
        let row = NSMenuItem(title: name, action: #selector(openHistoryCardRoom(_:)), keyEquivalent: "")
        row.target = self
        row.identifier = MenuCard.recent
        let chosen = HistoryCardRoom(room: item.id)
        row.representedObject = chosen
        if item.face == .room {
            let glyph = FabricSymbol.image(SymbolUse(item.access.sidebarSymbol, Self.historyCardGlyph, .regular))
            glyph?.isTemplate = true
            row.image = glyph
            return row
        }
        row.image = AvatarContent.conversation(face: item.face, roomID: item.id.rawValue, title: title).image(side: Self.historyCardPicture)
        let size = PersonPictureSize.avatar(Self.historyCardPicture)
        let picture = PersonPicture()
        picture.changed = { [weak row] state in
            if let row, state.pixels != nil {
                row.image = state.menuImage(size: size)
            }
        }
        let roomPhoto: MxcUri? = if case .media(let uri) = item.avatar { uri } else { nil }
        switch item.face {
        case .person(let user):
            picture.show(user, photo: item.personAvatar ?? roomPhoto, from: avatars, size: size)
        case .group(let lead, _) where roomPhoto == nil:
            picture.show(lead, photo: item.personAvatar, from: avatars, size: size)
        default:
            if let roomPhoto {
                picture.observe(roomPhoto, pixels: size.pixels, from: avatars)
            }
        }
        chosen.picture = picture
        return row
    }

    /// How the card names `item`: a group conversation as the DMs page names it, whichever list it was read from.
    private func historyCardTitle(of item: RoomListItem) -> String {
        if item.directMessageDate == nil, let title = recentGroupTitles[item.id] {
            return title
        }
        return RoomListText.title(item.title, locale: parts.locale)
    }

    /// Opens the conversation a History card row names.
    @objc func openHistoryCardRoom(_ sender: NSMenuItem) {
        guard let session, let chosen = sender.representedObject as? HistoryCardRoom else { return }
        session.open(chosen.room, origin: .pointer)
    }
}

/// The conversation a History card row opens, and its photo's demand while the row lives.
final class HistoryCardRoom: NSObject {
    /// The room.
    let room: RoomId
    /// The row's photo.
    var picture: PersonPicture?

    /// A row's room.
    init(room: RoomId) {
        self.room = room
    }
}
