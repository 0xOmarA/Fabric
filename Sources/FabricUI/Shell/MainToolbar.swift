package import AppKit
internal import Foundation
internal import FabricStrings
internal import FabricCore

/// The main window's compact toolbar (DESIGN.md 3.3.2): the band's controls as Slack's title bar draws them (plain
/// Back and Forward arrows, the search field from the conversation's leading edge, and Help at the trailing end). No
/// Show Sidebar and no history clock; the title is the conversation header's, and calls are the header's call split
/// button and the docked call bar: Slack's title bar carries nothing for a huddle (`huddles/038`, `huddles/031`), so
/// neither does this one, and a call's ticking duration never touches the toolbar.
///
/// The controls are one toolbar item, `ToolbarBandView`, that fills the toolbar and places its parts by the window's
/// geometry; nothing in it is glass, as nothing in Slack's title bar is.
///
/// ```swift
/// let toolbar = MainToolbar()
/// window.toolbar = toolbar.toolbar
/// toolbar.apply(.shown)
/// toolbar.history(ToolbarNavigation(back: .enabled, forward: .disabled))
/// ```
package final class MainToolbar: NSObject, NSToolbarDelegate {
    /// The toolbar.
    package let toolbar: NSToolbar
    /// The band's controls.
    package let band = ToolbarBandView()
    /// The search field.
    package var searchField: NSSearchField {
        band.searchField
    }
    /// The window the toolbar is in.
    package weak var window: NSWindow? {
        didSet {
            hideItemViewer()
        }
    }
    /// What the toolbar shows.
    package private(set) var state = ToolbarState.shown
    /// Whether Back and Forward have somewhere to go.
    package private(set) var navigation = ToolbarNavigation(back: .disabled, forward: .disabled)
    /// How often the toolbar brought its items to its state: once when it is built and once for each `apply`.
    package private(set) var rebuilds = 0
    /// Called when the search field's text is submitted (Return), with the text and the scope it searches.
    package var onSearch: (String, ToolbarSearchScope) -> Void = { _, _ in }
    /// What the search field searches: the account, or the conversation Find in Conversation scoped it to.
    package private(set) var searchScope = ToolbarSearchScope.account
    /// The placeholder naming the account [S19].
    private var accountPlaceholder = ""
    /// While the window's account is locked the search field and Back and Forward are disabled ([S20]), the field drawn
    /// at the system's disabled opacity.
    package var isLocked = false {
        didSet {
            searchField.isEnabled = !isLocked
            searchField.alphaValue = isLocked ? RailView.lockedAlpha : 1
            applyNavigation()
        }
    }

    /// The band: Back and Forward, the search field and Help.
    package static let bandItem = NSToolbarItem.Identifier("fabric.toolbar.band")

    /// A toolbar showing no call.
    override package init() {
        // Each window's toolbar is its own: toolbars sharing an identifier form a family whose items AppKit keeps in step.
        toolbar = NSToolbar(identifier: "FabricMainToolbar-\(UUID().uuidString)")
        super.init()
        toolbar.delegate = self
        toolbar.allowsUserCustomization = false
        toolbar.displayMode = .iconOnly
        searchField.setAccessibilityLabel(L10n.toolbarSearch())
        searchField.cell?.setAccessibilityLabel(L10n.toolbarSearch())
        searchField.target = self
        searchField.action = #selector(searchSubmitted(_:))
        searchField.sendsWholeSearchString = true
        band.onMove = { [weak self] in
            self?.hideItemViewer()
        }
        rebuild()
    }

    /// AppKit wraps the band in its toolbar item viewer, an accessibility group of its own with no name (an item's
    /// label names its viewer only when the item's view is one control) and AppKit's "Remove from toolbar" action. The
    /// viewer is taken out of the accessibility tree whenever the band moves into one in the toolbar's window, and when
    /// the toolbar learns its window, so VoiceOver reaches Back, Forward, the search field and Help directly in the
    /// toolbar, as 3.32.2 lists them. A band outside the window's toolbar (in its content) is left as it is.
    private func hideItemViewer() {
        guard let window, let content = window.contentView, !band.isDescendant(of: content),
            let frame = content.ancestorShared(with: band), let viewer = Self.view(holding: band, under: frame, outside: content)
        else {
            return
        }
        viewer.setAccessibilityElement(false)
    }

    /// The view under `root`, outside `content`, whose subviews hold `view`.
    private static func view(holding view: NSView, under root: NSView, outside content: NSView) -> NSView? {
        var pending = [root]
        while let candidate = pending.popLast() {
            if candidate.subviews.contains(where: { $0 === view }) {
                return candidate
            }
            pending += candidate.subviews.filter { $0 !== content }
        }
        return nil
    }

    /// The identifiers the toolbar holds in `state`, in order.
    package static func identifiers(for state: ToolbarState) -> [NSToolbarItem.Identifier] {
        switch state {
        case .hidden: []
        case .shown: [bandItem]
        }
    }

    /// Shows `state`.
    package func apply(_ state: ToolbarState) {
        self.state = state
        rebuild()
    }

    /// Enables Back and Forward by where the window's history can go.
    package func history(_ navigation: ToolbarNavigation) {
        self.navigation = navigation
        applyNavigation()
    }

    /// Names the window's account in the search field's placeholder [S19].
    package func searchPlaceholder(server: String) {
        accountPlaceholder = L10n.toolbarSearchPlaceholder(server: server)
        applyScope()
    }

    /// Scopes the search field: every conversation of the account, or one conversation (Find in Conversation, 3.6.1),
    /// which its placeholder names.
    package func scopeSearch(_ scope: ToolbarSearchScope) {
        searchScope = scope
        applyScope()
    }

    /// The placeholder of the scope.
    private func applyScope() {
        switch searchScope {
        case .account: searchField.placeholderString = accountPlaceholder
        case .conversation(_, let name): searchField.placeholderString = L10n.toolbarSearchInConversation(conversation: UserText(name))
        }
    }

    /// The identifiers the toolbar holds now.
    package var currentIdentifiers: [NSToolbarItem.Identifier] {
        toolbar.items.map(\.itemIdentifier)
    }

    /// The item of `identifier` if the toolbar holds it.
    package func item(_ identifier: NSToolbarItem.Identifier) -> NSToolbarItem? {
        toolbar.items.first { $0.itemIdentifier == identifier }
    }

    /// Brings the toolbar's items to the state.
    private func rebuild() {
        rebuilds += 1
        let wanted = Self.identifiers(for: state)
        toolbar.isVisible = !wanted.isEmpty
        if currentIdentifiers != wanted {
            while !toolbar.items.isEmpty {
                toolbar.removeItem(at: 0)
            }
            for (index, identifier) in wanted.enumerated() {
                toolbar.insertItem(withItemIdentifier: identifier, at: index)
            }
        }
        applyNavigation()
    }

    /// Back and Forward's enabled states; a disabled arrow draws at 42 percent.
    private func applyNavigation() {
        band.back.isEnabled = !isLocked && navigation.back == .enabled
        band.forward.isEnabled = !isLocked && navigation.forward == .enabled
    }

    /// The search field's text was submitted: a search of the text in the field's scope; an empty field goes back to
    /// searching the account.
    @objc private func searchSubmitted(_ sender: NSSearchField) {
        let text = sender.stringValue
        guard !text.trimmingCharacters(in: .whitespaces).isEmpty else {
            scopeSearch(.account)
            return
        }
        onSearch(text, searchScope)
    }

    // MARK: NSToolbarDelegate

    /// Builds the item of `itemIdentifier`.
    package func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier itemIdentifier: NSToolbarItem.Identifier, willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        switch itemIdentifier {
        case Self.bandItem:
            let item = NSToolbarItem(itemIdentifier: itemIdentifier)
            item.isBordered = false
            item.label = ""
            item.visibilityPriority = .high
            // A lower bound alone lets the toolbar stretch the band over the room it has (an upper bound, even a large
            // one, makes it measure the band at nothing).
            band.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                band.heightAnchor.constraint(equalToConstant: ToolbarBandView.controlHeight),
                band.widthAnchor.constraint(greaterThanOrEqualToConstant: 240),
            ])
            item.view = band
            item.autovalidates = false
            return item
        default:
            return nil
        }
    }

    /// The items the toolbar may hold.
    package func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [Self.bandItem]
    }

    /// The items of the state.
    package func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        Self.identifiers(for: state)
    }
}

/// What the toolbar's search field searches.
nonisolated package enum ToolbarSearchScope: Sendable, Equatable {
    /// Every conversation of the window's account.
    case account
    /// One conversation, by its ID and name.
    case conversation(String, name: String)
}

/// What the toolbar shows.
nonisolated package enum ToolbarState: Sendable, Equatable {
    /// Nothing: the store cannot open and the toolbar is hidden ([S31]).
    case hidden
    /// The band of 3.3.2.
    case shown
}

/// Whether Back and Forward have somewhere to go.
nonisolated package struct ToolbarNavigation: Sendable, Equatable {
    /// Back.
    package let back: ItemEnablement
    /// Forward.
    package let forward: ItemEnablement

    /// Back and Forward as given.
    package init(back: ItemEnablement, forward: ItemEnablement) {
        self.back = back
        self.forward = forward
    }
}

/// Whether an item can be used now.
nonisolated package enum ItemEnablement: Sendable, Hashable {
    /// Enabled.
    case enabled
    /// Disabled.
    case disabled
}

/// What the conversation's call button offers (DESIGN.md 3.29's placing fact, [D26]): drawn by the header's call split
/// button, and its menu mirrors the Conversation menu's call items.
nonisolated package enum CallToolbarItem: Sendable, Hashable {
    /// No call can be placed here: the button is absent.
    case hidden
    /// The placing menu (Video Call, Voice Call, Share My Screen…).
    case menu(ItemEnablement)
    /// A call in this conversation rings or runs: the button joins it.
    case join(JoinItem)
}

/// The Join state of the call button.
nonisolated package struct JoinItem: Sendable, Hashable {
    /// What pressing it does.
    package let purpose: JoinPurpose
    /// Whether it can be pressed.
    package let enablement: ItemEnablement
    /// Whether the call under way has negotiated video: the in-call button draws `video.fill`, else `phone.fill`.
    package let video: Bool

    /// A Join item for `purpose`, `enablement`, of a call with video when `video` holds.
    package init(purpose: JoinPurpose, enablement: ItemEnablement, video: Bool = false) {
        self.purpose = purpose
        self.enablement = enablement
        self.video = video
    }
}

/// What the Join state does.
nonisolated package enum JoinPurpose: Sendable, Hashable {
    /// Answers the call ringing for the user, as the ring mirror's Accept does.
    case answer
    /// Brings the call window forward, as Window › Call Window does.
    case showCall
}
