package import AppKit
package import FabricCore
internal import FabricPresentation
internal import FabricStrings
package import FabricUI

/// The Dock menu as AppKit shows it (DESIGN.md 3.28.2, 3.28.3): system menu items without symbols ([C65]), section
/// headers the user cannot choose, each conversation's account as `NSMenuItem.subtitle` when several accounts are
/// signed in, and Show All Mentions as a submenu of the accounts then, drawn as the account menu draws them (avatar,
/// display name, user ID as subtitle) without a checkmark or badge.
///
/// ```swift
/// let menu = DockMenuBuilder.menu(DockMenuContent.entries(facts), actions: actions, locale: locale)
/// ```
package enum DockMenuBuilder {
    /// The side of an account's avatar in the submenu (the account menu's, [S19]).
    static let avatarSide = FabricMetric[.accountMenuAvatar]
    /// The identifier of the Dock menu and its Show All Mentions submenu, which name every signed-in account's
    /// conversations: while one is open, each account's departure ends its tracking (`MainWindowController.menuBegan`).
    package static let menuIdentifier = NSUserInterfaceItemIdentifier("fabric.dockMenu")

    /// The menu of `entries`, whose items call `actions`.
    package static func menu(
        _ entries: [DockMenuEntry], actions: DockMenuActions, locale: Locale,
        picture: (AccountKey) -> (MxcUri?, (any RoomAvatarImages)?) = { _ in (nil, nil) }
    ) -> NSMenu {
        let menu = NSMenu()
        menu.identifier = menuIdentifier
        menu.autoenablesItems = false
        for entry in entries {
            menu.addItem(item(of: entry, actions: actions, locale: locale, picture: picture))
        }
        return menu
    }

    /// The item of one entry.
    private static func item(
        of entry: DockMenuEntry, actions: DockMenuActions, locale: Locale, picture: (AccountKey) -> (MxcUri?, (any RoomAvatarImages)?)
    ) -> NSMenuItem {
        switch entry {
        case .header(let section):
            return NSMenuItem.sectionHeader(title: title(of: section))
        case .conversation(let conversation, let section, let subtitle):
            let item = DockMenuTarget.item(title: conversation.name) {
                actions.open(conversation.account, conversation.room, section)
            }
            item.subtitle = subtitle
            return item
        case .showAllMentions(.single(let account, let enabled)):
            let item = DockMenuTarget.item(title: L10n.dockShowAllMentions()) {
                actions.showMentions(account)
            }
            item.isEnabled = enabled
            return item
        case .showAllMentions(.accounts(let choices)):
            let item = NSMenuItem(title: L10n.dockShowAllMentions(), action: nil, keyEquivalent: "")
            let submenu = NSMenu(title: L10n.dockShowAllMentions())
            submenu.identifier = menuIdentifier
            submenu.autoenablesItems = false
            for choice in choices {
                let account = DockMenuTarget.item(title: choice.name) {
                    actions.showMentions(choice.account)
                }
                account.subtitle = choice.user.rawValue
                account.isEnabled = choice.enabled
                let (uri, source) = picture(choice.account)
                account.show(person: choice.user, photo: uri, from: source, side: avatarSide)
                submenu.addItem(account)
            }
            item.submenu = submenu
            return item
        case .separator:
            return .separator()
        case .accountsUnreadable:
            let item = NSMenuItem(title: AppCopy.dockAccountsUnreadable, action: nil, keyEquivalent: "")
            item.isEnabled = false
            return item
        case .newMessage(let enabled):
            let item = DockMenuTarget.item(title: L10n.menuNewMessage()) {
                actions.newMessage()
            }
            item.isEnabled = enabled
            return item
        }
    }

    /// A section's header text.
    static func title(of section: DockSection) -> String {
        switch section {
        case .notDelivered: L10n.dockNotDelivered()
        case .mentions: L10n.dockMentions()
        }
    }
}

/// What the Dock menu's items do.
package struct DockMenuActions {
    /// Opens a conversation of a section in the main window, switching the window's account first when needed.
    package let open: (AccountKey, RoomId, DockSection) -> Void
    /// Opens an account's Mentions view in the main window.
    package let showMentions: (AccountKey) -> Void
    /// Starts a new message, as File › New Message does.
    package let newMessage: () -> Void

    /// Actions from their closures.
    package init(open: @escaping (AccountKey, RoomId, DockSection) -> Void, showMentions: @escaping (AccountKey) -> Void, newMessage: @escaping () -> Void) {
        self.open = open
        self.showMentions = showMentions
        self.newMessage = newMessage
    }
}

/// What VoiceOver reads for an item of the Dock menu (DESIGN.md 3.28.3): its title, then its subtitle ("Book Club,
/// Personal"), "menu" for an item that opens a submenu, and "dimmed" for one that cannot be chosen. Section headers
/// are read by their title.
package enum DockMenuAnnouncement {
    /// The spoken text of `item`.
    package static func text(of item: NSMenuItem) -> String {
        var parts = [item.title]
        if let subtitle = item.subtitle, !subtitle.isEmpty {
            parts.append(subtitle)
        }
        if item.hasSubmenu {
            parts.append(L10n.dockSubmenuAnnouncement())
        }
        if !item.isEnabled, !item.isSectionHeader {
            parts.append(L10n.dockDimmedAnnouncement())
        }
        return parts.joined(separator: ", ")
    }
}

/// The target of one Dock menu item: it holds the item's action, and the item holds it as its represented object, so
/// the target lives exactly as long as the item.
final class DockMenuTarget: NSObject {
    /// What choosing the item does.
    private let action: () -> Void

    /// A target running `action`.
    private init(action: @escaping () -> Void) {
        self.action = action
    }

    /// An enabled item titled `title` that runs `action` when chosen.
    static func item(title: String, action: @escaping () -> Void) -> AccountPhotoMenuItem {
        let target = DockMenuTarget(action: action)
        let item = AccountPhotoMenuItem(title: title, action: #selector(choose(_:)), keyEquivalent: "")
        item.target = target
        item.representedObject = target
        return item
    }

    /// The item was chosen.
    @objc func choose(_ sender: NSMenuItem) {
        action()
    }
}

/// An account's native menu item, whose picture can change without replacing the menu item.
nonisolated final class AccountPhotoMenuItem: NSMenuItem {
    /// The subscription owned by this item.
    @MainActor private var picture: AccountMenuPhoto?

    /// Shows the account's decoded image or requests it from that account.
    @MainActor func show(person user: UserId, photo: MxcUri?, from source: (any RoomAvatarImages)?, side: CGFloat) {
        image = AvatarContent.defaultAvatar(userID: user).image(side: side)
        picture = source.map { AccountMenuPhoto(item: self, source: $0, side: side) }
        picture?.show(user, photo: photo)
    }

    /// A menu avatar clipped to the standard avatar shape.
    @MainActor static func rounded(_ photo: CGImage, side: CGFloat) -> NSImage {
        NSImage(size: CGSize(width: side, height: side), flipped: false) { rect in
            guard let context = NSGraphicsContext.current?.cgContext else {
                return false
            }
            context.addPath(Shapes.roundedRect(rect, radius: FabricMetric.avatarRadius(side: rect.width)))
            context.clip()
            context.draw(photo, in: rect)
            return true
        }
    }
}

/// The account photo work that ends when a native menu item goes away.
@MainActor
private final class AccountMenuPhoto {
    /// The native menu item receiving the picture.
    private weak var item: NSMenuItem?
    /// The account through which the item requests its picture.
    private weak var avatars: (any RoomAvatarImages)?
    /// The size of the menu's picture.
    private let side: CGFloat
    /// The media subscription while this item lives.
    private var token: MediaInterestToken?
    /// The local member read for an account whose own profile has not been read.
    private let lookup = ModelTasks()

    /// Binds the menu item's picture to the account that the item represents.
    init(item: NSMenuItem, source: any RoomAvatarImages, side: CGFloat) {
        self.item = item
        avatars = source
        self.side = side
    }

    /// Reads the local member profile if the own profile has not supplied a photo.
    func show(_ user: UserId, photo: MxcUri?) {
        if let photo {
            load(photo)
        } else if let source = avatars {
            lookup.spawn { [weak self, weak source] in
                if let uri = await source?.photoAddress(of: user, in: nil), !Task.isCancelled {
                    self?.load(uri)
                }
            }
        }
    }

    /// Uses a kept picture immediately and refreshes from the account's media.
    private func load(_ uri: MxcUri) {
        guard let avatars else {
            return
        }
        if let photo = avatars.keptPhoto(uri) {
            item?.image = AccountPhotoMenuItem.rounded(photo, side: side)
        }
        let side = side
        token = avatars.subscribe(uri, pixels: Int((side * 2).rounded())) { [weak self] photo in
            self?.item?.image = AccountPhotoMenuItem.rounded(photo, side: side)
        }
    }

    /// Closing the menu drops its photo demand.
    isolated deinit {
        if let token {
            avatars?.release(token)
        }
    }
}
