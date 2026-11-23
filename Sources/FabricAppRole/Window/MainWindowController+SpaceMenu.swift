package import AppKit
package import FabricAccount
package import FabricCore
internal import FabricPresentation
internal import FabricStrings
internal import FabricUI

/// The space menu (DESIGN.md 3.5.2): one menu for a space tile's secondary click and the list header's name and chevron
/// in a space scope. Space Details…; Browse Conversations; Invite People…; Add Conversations…; Space Settings…;
/// separator; Leave Space…; each item under the gate of the same item in [S13]'s Space Info.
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
        let details = DetailsMenuItem(title: L10n.menuSpaceDetails()) { [weak self] in self?.showSpaceDetails(space) }
        let browse = DetailsMenuItem(title: L10n.spaceMenuBrowse()) { [weak self] in self?.presentSpaceExplorer(of: space) }
        let invite = DetailsMenuItem(title: L10n.detailsInvitePeople()) { [weak self] in self?.presentInvite(to: space) }
        let add = DetailsMenuItem(title: L10n.detailsAddConversations()) { [weak self] in self?.openSpaceDetails(space, then: .addConversations) }
        let settings = DetailsMenuItem(title: L10n.spaceMenuSettings()) { [weak self] in self?.openSpaceDetails(space, tab: .settings) }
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
        menu.install(details: details, browse: browse, invite: invite, add: add, settings: settings, leave: leave)
        menu.apply(SpaceMenuGates(facts: nil, account: session?.capabilities.current))
        return menu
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
        }
    }

    /// Opens the details sheet of `space` on `tab`, then runs `command` on it (Add Conversations… pushes its page).
    private func openSpaceDetails(_ space: RoomId, tab: DetailsTab = .about, then command: DetailsCommand? = nil) {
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
    /// The separator before Leave Space….
    private let separator = NSMenuItem.separator()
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

    /// Adds the items in the menu's order.
    @MainActor func install(details: NSMenuItem, browse: NSMenuItem, invite: NSMenuItem, add: NSMenuItem, settings: NSMenuItem, leave: NSMenuItem) {
        gated = [(browse, \.browse), (invite, \.invite), (add, \.add), (settings, \.settings), (leave, \.leave)]
        for item in [details, browse, invite, add, settings, separator, leave] {
            addItem(item)
        }
    }

    /// Shows the items `gates` allow.
    @MainActor package func apply(_ gates: SpaceMenuGates) {
        self.gates = gates
        for (item, gate) in gated {
            item.isHidden = !gates[keyPath: gate]
        }
        separator.isHidden = !gates.leave
    }

    /// The menu is about to open: its gates are read again.
    @MainActor package func menuNeedsUpdate(_ menu: NSMenu) {
        read(self)
    }
}
