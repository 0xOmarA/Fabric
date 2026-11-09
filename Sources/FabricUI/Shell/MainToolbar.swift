package import AppKit
internal import Foundation
internal import FabricStrings
internal import FabricCore

/// The main window's compact toolbar (DESIGN.md 3.3.2): the band's controls as Slack's title bar draws them (plain
/// Back and Forward arrows, the search field from the conversation's leading edge, and Help at the trailing end), and
/// the in-call item after the band only while a call runs. No Show Sidebar and no history clock; the title is the
/// conversation header's and calls are the header's call split button.
///
/// The controls are one toolbar item, `ToolbarBandView`, that fills the toolbar and places its parts by the window's
/// geometry; nothing in it is glass, as nothing in Slack's title bar is.
///
/// ```swift
/// let toolbar = MainToolbar()
/// window.toolbar = toolbar.toolbar
/// toolbar.apply(.shown(call: .none))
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
    /// What the in-call item shows (3.25.2), while it shows.
    package private(set) var inCallContent: InCallItemContent?
    /// The window the toolbar is in, whose title bar holds the view VoiceOver reads for the in-call item.
    package weak var window: NSWindow?
    /// What the toolbar shows.
    package private(set) var state = ToolbarState.shown(call: .none)
    /// Whether Back and Forward have somewhere to go.
    package private(set) var navigation = ToolbarNavigation(back: .disabled, forward: .disabled)
    /// Called when the in-call item is pressed.
    package var onCall: () -> Void = {}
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
    /// The in-call item.
    package static let inCall = NSToolbarItem.Identifier("fabric.toolbar.inCall")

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
        rebuild()
    }

    /// The identifiers the toolbar holds in `state`, in order.
    package static func identifiers(for state: ToolbarState) -> [NSToolbarItem.Identifier] {
        switch state {
        case .hidden:
            return []
        case .shown(.none):
            return [bandItem]
        case .shown(.shown):
            return [bandItem, inCall]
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
        if case .shown(.shown(let content)) = state {
            inCallContent = content
            if let item = item(Self.inCall) {
                Self.show(content, in: item)
                speak(content)
            }
        } else {
            inCallContent = nil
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

    /// The in-call item's press.
    @objc private func callPressed(_ sender: Any?) {
        onCall()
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
        case Self.inCall:
            let call = NSToolbarItem(itemIdentifier: itemIdentifier)
            call.isBordered = true
            call.style = .prominent
            call.backgroundTintColor = FabricColor.color(.callActive)
            call.target = self
            call.action = #selector(callPressed(_:))
            call.autovalidates = false
            if let content = inCallContent {
                Self.show(content, in: call)
            }
            return call
        default:
            return nil
        }
    }

    /// Shows `content` in the in-call item: the system's prominent item in Slack's huddle green, its glyph and its
    /// label as the item's image and title, "Call with Ava Chen" as its label for VoiceOver and the overflow menu, its
    /// tooltip, and whether it can be pressed (Join offline cannot).
    private static func show(_ content: InCallItemContent, in item: NSToolbarItem) {
        item.image = FabricSymbol.image(SymbolUse(content.symbol, 14, .semibold))
        item.title = content.title
        item.label = content.accessibilityLabel
        item.toolTip = content.toolTip
        item.isEnabled = content.isEnabled
    }

    /// Gives VoiceOver the in-call item's value: "Join", "Calling", "Connecting", the duration in words ("12 minutes, 4
    /// seconds") or "On hold" (3.25.2). The system draws the prominent item in a view of its own and offers no value for
    /// it, so the value goes on that view: the accessibility element holding the button that sends the item's action
    /// here, found under the window's accessibility children (the toolbar's view among them). The view exists once the
    /// window has laid the item out, so a first showing lays the window out now; the view keeps the value while the
    /// item's title changes each second, and a new view (the item inserted again) is given it by the next showing.
    /// Setting the value posts no announcement, so the per-second change is never spoken.
    private func speak(_ content: InCallItemContent) {
        guard let window else {
            return
        }
        var element = inCallElement(in: window)
        if element == nil {
            window.layoutIfNeeded()
            element = inCallElement(in: window)
        }
        element?.setAccessibilityValue(content.accessibilityValue())
    }

    /// The view the system draws the in-call item in, once the window has laid it out; nil while the item does not
    /// show.
    package var inCallView: NSView? {
        guard inCallContent != nil, let window else {
            return nil
        }
        return inCallElement(in: window)
    }

    /// The accessibility element VoiceOver reads for the in-call item in `window`.
    private func inCallElement(in window: NSWindow) -> NSView? {
        for case let view as NSView in window.accessibilityChildren() ?? [] {
            if let found = inCallElement(in: view, nearest: nil) {
                return found
            }
        }
        return nil
    }

    /// The nearest accessibility element at or above the button under `view` whose press reaches `callPressed(_:)`,
    /// `nearest` being the nearest one above `view`.
    private func inCallElement(in view: NSView, nearest: NSView?) -> NSView? {
        let nearest = view.isAccessibilityElement() ? view : nearest
        if let control = view as? NSControl, control.target === self, control.action == #selector(callPressed(_:)) {
            return nearest
        }
        for sub in view.subviews {
            if let found = inCallElement(in: sub, nearest: nearest) {
                return found
            }
        }
        return nil
    }

    /// The items the toolbar may hold.
    package func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [Self.bandItem, Self.inCall]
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
    /// The items of 3.3.2, with the in-call item when a call runs.
    case shown(call: InCallItem)
}

/// The in-call item (3.3.2, 3.25.2, [S25]).
nonisolated package enum InCallItem: Sendable, Equatable {
    /// No call rings for the user, rings for the peer, connects, is live or held: the item is absent.
    case none
    /// The item follows the call: its glyph, its label and what a press does.
    case shown(InCallItemContent)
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
