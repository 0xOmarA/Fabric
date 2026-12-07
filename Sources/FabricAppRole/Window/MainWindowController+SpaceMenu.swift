package import AppKit
package import FabricAccount
package import FabricCore
internal import FabricComponents
internal import FabricPresentation
internal import FabricStrings
internal import FabricUI

/// The space menu (DESIGN.md 3.5.2): one menu for a space tile's secondary click and the list header's name and chevron
/// in a space scope, grouped as Slack's workspace menu: the space's picture, name and address; Invite people to the
/// space, Add conversations…, Browse conversations; Preferences ⌘,, Space settings…, Space details…; the signed-in
/// accounts, Add account… and Sign out…, as Home's menu ends; Leave space…; each gated item under the gate of the same
/// item in [S13]'s Space Info.
///
/// The gates come from the space's details facts, which are read from the store, so the menu shows its ungated items at
/// once and the gated ones when the read lands (fast enough that the menu is still opening); a menu opened again shows
/// its last gates at once and reads them again.
extension MainWindowController {
    /// The space menu of `space` in the shown account.
    package func spaceMenu(of space: RoomId) -> NSMenu {
        let menu = SpaceMenu(space: space) { [weak self] menu in
            self?.readGates(of: menu)
        }
        let details = DetailsMenuItem(title: L10n.cardSpaceDetails()) { [weak self] in self?.showSpaceDetails(space) }
        let browse = DetailsMenuItem(title: L10n.cardBrowseConversations()) { [weak self] in self?.presentSpaceExplorer(of: space) }
        let name = session.flatMap { spaceName(of: space, in: $0) }
        let invite = DetailsMenuItem(title: name.map { L10n.spaceMenuInviteTo(space: $0) } ?? L10n.detailsInvitePeople()) { [weak self] in
            self?.presentInvite(to: space)
        }
        let add = DetailsMenuItem(title: L10n.detailsAddConversations()) { [weak self] in self?.openSpaceDetails(space, then: .addConversations) }
        let settings = DetailsMenuItem(title: L10n.cardSpaceSettings()) { [weak self] in self?.openSpaceDetails(space, tab: .settings) }
        let leave = DetailsMenuItem(title: L10n.detailsLeaveSpace()) { [weak self] in
            guard let self, let session = self.session else {
                return
            }
            self.confirmLeave(space, of: session)
        }
        leave.drawsAsDestructive()
        let actions: [(NavigationShortcuts.SpaceAction, NSMenuItem)] = [
            (.details, details), (.browse, browse), (.invite, invite), (.add, add), (.settings, settings), (.leave, leave),
        ]
        for (action, item) in actions {
            item.identifier = NSUserInterfaceItemIdentifier(action.command.id)
            Self.applyShortcut(action.command, to: item)
        }
        // Slack's workspace menu: the space's picture, name and address over the actions, and Preferences with its keys.
        if let name {
            let head = NSMenuItem(title: name, action: nil, keyEquivalent: "")
            head.identifier = MenuCard.workspace
            head.isEnabled = false
            head.image = SpaceTileInitials.image(name: name, roomID: space.rawValue, locale: parts.locale, side: MenuCard.personAvatar)
            showSpacePhoto(of: space, on: head)
            head.subtitle = session.map { Self.spaceAddress(alias: nil, session: $0) }
            menu.header = head
        }
        let preferences = NSMenuItem(title: L10n.menuPreferences(), action: FabricMenuAction.openSettings.selector, keyEquivalent: "")
        Self.applyShortcut(WindowShortcuts.settings, to: preferences)
        menu.install(
            details: details, browse: browse, invite: invite, add: add, preferences: preferences, settings: settings,
            accounts: accountItems() + accountActions(), leave: leave)
        menu.apply(SpaceMenuGates(facts: nil, account: session?.capabilities.current))
        return menu
    }

    /// Puts the space's photo on the menu's head once decoded, as its rail tile shows it; the head keeps the demand.
    private func showSpacePhoto(of space: RoomId, on head: NSMenuItem) {
        guard let session, let photo = session.rail.displayed.first(where: { $0.id == space })?.avatar else { return }
        let side = MenuCard.personAvatar
        let picture = PersonPicture()
        picture.changed = { [weak head] state in
            if let head, let pixels = state.pixels {
                head.image = SpaceTileInitials.image(photo: pixels, side: side)
            }
        }
        head.representedObject = picture
        picture.observe(photo, pixels: PersonPictureSize.avatar(side).pixels, from: session.avatars)
    }

    /// The space selected in Home or directly under the keyboard in the rail.
    var spaceForShortcut: RoomId? {
        guard let session, lockedSlots.state == .active else { return nil }
        let rail = session.rail
        if let focused = window?.firstResponder, let slot = rail.tiles.firstIndex(where: { $0 === focused }), rail.displayed.indices.contains(slot) {
            return rail.displayed[slot].id
        }
        return rail.chosen
    }

    /// Applies the same current gates as the space menu before performing its existing item.
    func performSpaceShortcut(_ action: NavigationShortcuts.SpaceAction) {
        guard let space = spaceForShortcut, let session, let menu = spaceMenu(of: space) as? SpaceMenu else { return }
        let readers = session.surface.readers
        let user = session.surface.account.userId
        tasks.spawn { [weak self, weak session] in
            let facts = await Self.readDetails(of: space, for: user, readers: readers)
            guard let self, let session, self.session === session, self.spaceForShortcut == space else { return }
            menu.apply(SpaceMenuGates(facts: facts, account: session.capabilities.current))
            guard let item = menu.items.first(where: { $0.identifier?.rawValue == action.command.id && !$0.isHidden && $0.isEnabled }),
                let selector = item.action
            else { return }
            NSApp.sendAction(selector, to: item.target, from: item)
        }
    }

    /// Reads the gates of `menu`'s space in the shown account and applies them, unless the account changed meanwhile.
    private func readGates(of menu: SpaceMenu) {
        guard let session, let space = menu.space else {
            return
        }
        let readers = session.surface.readers
        let user = session.surface.account.userId
        tasks.spawn { [weak self, weak session, weak menu] in
            let facts = await Self.readDetails(of: space, for: user, readers: readers)
            guard let self, let session, self.session === session, let menu else {
                return
            }
            menu.apply(SpaceMenuGates(facts: facts, account: session.capabilities.current))
            menu.header?.subtitle = Self.spaceAddress(alias: facts?.alias, session: session)
        }
    }

    /// The address the workspace menu's header shows under the space's name: its alias, else its server's name.
    private static func spaceAddress(alias: String?, session: AccountSession) -> String {
        alias ?? String(session.surface.account.userId.rawValue.split(separator: ":", maxSplits: 1).last ?? "")
    }

    /// Opens the details sheet of `space` on `tab`, then runs `command` on it (Add Conversations… pushes its page).
    func openSpaceDetails(_ space: RoomId, tab: DetailsTab = .about, then command: DetailsCommand? = nil) {
        guard let session else {
            return
        }
        openDetails(of: space, in: session, shownOnly: false, tab: tab, then: command)
    }
}

/// Which of the space menu's gated items show (3.5.2, as [S13]'s Space Info gates them).
package struct SpaceMenuGates: Sendable, Equatable {
    /// Browse Conversations: absent for a guest (ES 1.4.7).
    package var browse: Bool
    /// Invite People…: the user's power reaches the space's `invite` level.
    package var invite: Bool
    /// Add Conversations…: the user may send `m.space.child` in the space.
    package var add: Bool
    /// Space Settings…: the user may change something in the space's settings.
    package var settings: Bool
    /// Leave Space…: the user is joined.
    package var leave: Bool

    /// The gates `facts` and `account` give; while the facts are not read (nil), only the account's.
    package init(facts: DetailsRoomFacts?, account: AccountCapabilities?) {
        browse = account?.availability(of: .browseSpace) == .offered
        guard let facts, let account else {
            invite = false
            add = false
            settings = false
            leave = false
            return
        }
        let joined = facts.membership == .joined
        invite = DetailsPlan.canInvite(facts: facts, account: account)
        add = joined && DetailsPlan.allowed(facts.capabilities, "m.space.child")
        settings = DetailsPlan.settingsTab(facts: facts, account: account) != nil
        leave = joined
    }
}

/// The space menu's items, shown and hidden by their gates; the menu reads its gates again each time it opens.
nonisolated package final class SpaceMenu: NSMenu, NSMenuDelegate {
    /// The space; nil only for a menu decoded from an archive, which Fabric never makes.
    package let space: RoomId?
    /// Starts a read of the gates.
    private let read: @MainActor (SpaceMenu) -> Void
    /// The gated items.
    private var gated: [(item: NSMenuItem, gate: KeyPath<SpaceMenuGates, Bool>)] = []
    /// The space's picture, name and address over the actions, when the rail names the space.
    @MainActor package var header: NSMenuItem?
    /// The gates applied last.
    package private(set) var gates: SpaceMenuGates?

    /// An empty menu of `space` that calls `read` when it opens.
    @MainActor init(space: RoomId, read: @escaping @MainActor (SpaceMenu) -> Void) {
        self.space = space
        self.read = read
        super.init(title: "")
        delegate = self
    }

    /// Menus are built in code only.
    required init(coder: NSCoder) {
        space = nil
        read = { _ in }
        super.init(coder: coder)
    }

    /// Adds the items in the menu's order, in Slack's workspace menu's groups.
    @MainActor func install(
        details: NSMenuItem, browse: NSMenuItem, invite: NSMenuItem, add: NSMenuItem, preferences: NSMenuItem, settings: NSMenuItem,
        accounts: [NSMenuItem], leave: NSMenuItem
    ) {
        gated = [(browse, \.browse), (invite, \.invite), (add, \.add), (settings, \.settings), (leave, \.leave)]
        if let header {
            addItem(header)
            addItem(.separator())
        }
        // Home's account block, as Slack's workspace menu reads the same wherever it opens; the space's Leave after it.
        let groups = [[invite, add, browse], [preferences, settings, details], accounts, [leave]].filter { !$0.isEmpty }
        for (index, group) in groups.enumerated() {
            if index > 0 {
                addItem(.separator())
            }
            group.forEach(addItem)
        }
    }

    /// Shows the items `gates` allow.
    @MainActor package func apply(_ gates: SpaceMenuGates) {
        self.gates = gates
        for (item, gate) in gated {
            item.isHidden = !gates[keyPath: gate]
        }
    }

    /// The menu is about to open: its gates are read again.
    @MainActor package func menuNeedsUpdate(_ menu: NSMenu) {
        read(self)
    }
}
