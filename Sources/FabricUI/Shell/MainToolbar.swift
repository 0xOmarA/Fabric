package import AppKit
internal import Foundation
internal import FabricStrings
internal import FabricCore

/// The main window's compact toolbar (DESIGN.md 3.3.2): Show Sidebar, a flexible space, the Back and Forward capsule,
/// the search field centred on the window at the system's width, a flexible space, and the in-call item only while a
/// call runs. No sidebar tracking separator, history clock or help button; the title is the conversation header's and
/// calls are the header's call split button.
///
/// The toolbar glass sits on the band, so it takes its dark look in both modes (2.9); Fabric sets no width on the
/// search field (R4: the compact toolbar keeps the centred item at 325 pt).
///
/// ```swift
/// let toolbar = MainToolbar()
/// window.toolbar = toolbar.toolbar
/// toolbar.apply(.shown(call: .none))
/// toolbar.history(back: .enabled, forward: .disabled)
/// ```
package final class MainToolbar: NSObject, NSToolbarDelegate {
    /// The toolbar.
    package let toolbar: NSToolbar
    /// The search item, centred.
    package let search = NSSearchToolbarItem(itemIdentifier: MainToolbar.search)
    /// The in-call item's button: its glyph and label (3.25.2).
    package let inCallButton = InCallItemButton()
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
            search.searchField.isEnabled = !isLocked
            search.searchField.alphaValue = isLocked ? RailView.lockedAlpha : 1
            applyNavigation()
        }
    }

    /// Back and Forward, one capsule.
    package static let backForward = NSToolbarItem.Identifier("fabric.toolbar.backForward")
    /// Back, inside the capsule.
    package static let back = NSToolbarItem.Identifier("fabric.toolbar.back")
    /// Forward, inside the capsule.
    package static let forward = NSToolbarItem.Identifier("fabric.toolbar.forward")
    /// The search field.
    package static let search = NSToolbarItem.Identifier("fabric.toolbar.search")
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
        toolbar.centeredItemIdentifiers = [Self.search]
        search.searchField.setAccessibilityLabel(L10n.toolbarSearch())
        search.searchField.target = self
        search.searchField.action = #selector(searchSubmitted(_:))
        search.searchField.sendsWholeSearchString = true
        rebuild()
    }

    /// The identifiers the toolbar holds in `state`, in order.
    package static func identifiers(for state: ToolbarState) -> [NSToolbarItem.Identifier] {
        switch state {
        case .hidden:
            return []
        case .shown(.none):
            return [.toggleSidebar, .flexibleSpace, backForward, search, .flexibleSpace]
        case .shown(.shown):
            return [.toggleSidebar, .flexibleSpace, backForward, search, .flexibleSpace, inCall]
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
        case .account: search.searchField.placeholderString = accountPlaceholder
        case .conversation(_, let name): search.searchField.placeholderString = L10n.toolbarSearchInConversation(conversation: UserText(name))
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
            inCallButton.show(content)
            item(Self.inCall)?.label = content.title
            item(Self.inCall)?.toolTip = content.toolTip
        }
        applyNavigation()
    }

    /// Back and Forward's enabled states; Forward draws at 42 percent while there is nowhere to go (the system's
    /// disabled look).
    private func applyNavigation() {
        guard let group = item(Self.backForward) as? NSToolbarItemGroup else {
            return
        }
        for sub in group.subitems {
            switch sub.itemIdentifier {
            case Self.back: sub.isEnabled = !isLocked && navigation.back == .enabled
            case Self.forward: sub.isEnabled = !isLocked && navigation.forward == .enabled
            default: break
            }
        }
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
        case Self.search:
            return search
        case Self.backForward:
            let back = NSToolbarItem(itemIdentifier: Self.back)
            back.image = FabricSymbol.image(SymbolUse(.chevronLeft, 13.5, .semibold))
            back.label = L10n.toolbarBack()
            back.toolTip = L10n.toolbarBack()
            back.action = FabricMenuAction.goBack.selector
            back.autovalidates = false
            let forward = NSToolbarItem(itemIdentifier: Self.forward)
            forward.image = FabricSymbol.image(SymbolUse(.chevronRight, 13.5, .semibold))
            forward.label = L10n.toolbarForward()
            forward.toolTip = L10n.toolbarForward()
            forward.action = FabricMenuAction.goForward.selector
            forward.autovalidates = false
            let group = NSToolbarItemGroup(itemIdentifier: itemIdentifier)
            group.subitems = [back, forward]
            group.label = L10n.toolbarBack()
            return group
        case Self.inCall:
            let call = NSToolbarItem(itemIdentifier: itemIdentifier)
            call.isBordered = true
            call.style = .prominent
            call.backgroundTintColor = FabricColor.color(.callActive)
            inCallButton.target = self
            inCallButton.action = #selector(callPressed(_:))
            call.view = inCallButton
            call.autovalidates = false
            return call
        default:
            return nil
        }
    }

    /// The items the toolbar may hold.
    package func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [.toggleSidebar, .flexibleSpace, Self.backForward, Self.search, Self.inCall]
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

/// The in-call item's content (3.25.2): a 14 pt `phone.fill` or `video.fill` and, 6 pt after it, the label in 13 pt
/// Semibold with tabular digits, 12 pt from each side of the 28 pt capsule the toolbar draws in `callActive` around it.
/// The label is white, as on the system's prominent items. VoiceOver reads "Call with Ava Chen" and the spoken label as its
/// value, which changes each second without being announced.
package final class InCallItemButton: NSButton {
    /// The capsule's height.
    package static let height: CGFloat = 28
    /// The space from each side of the capsule to its glyph and label.
    package static let padding: CGFloat = 12
    /// The space between the glyph and the label.
    package static let spacing: CGFloat = 6

    /// The content shown.
    package private(set) var content: InCallItemContent?

    /// An empty item.
    package init() {
        super.init(frame: CGRect(x: 0, y: 0, width: 80, height: Self.height))
        isBordered = false
        imagePosition = .imageLeading
        imageHugsTitle = true
        contentTintColor = FabricColor.color(.onPrimary)
        identifier = NSUserInterfaceItemIdentifier("fabric.toolbar.inCall.button")
        setButtonType(.momentaryPushIn)
    }

    /// Buttons are built in code only.
    required init?(coder: NSCoder) {
        nil
    }

    /// Shows `content`'s glyph, label, tooltip and accessibility.
    package func show(_ content: InCallItemContent) {
        guard content != self.content else {
            return
        }
        self.content = content
        image = FabricSymbol.image(SymbolUse(content.symbol, 14, .semibold))
        attributedTitle = NSAttributedString(
            string: " " + content.title, attributes: [.font: Self.font, .foregroundColor: FabricColor.color(.onPrimary), .kern: 0])
        toolTip = content.toolTip
        setAccessibilityLabel(content.accessibilityLabel)
        setAccessibilityValue(content.accessibilityValue())
        isEnabled = content.isEnabled
        invalidateIntrinsicContentSize()
    }

    /// The `callActive` capsule under the glyph and the label: the toolbar draws no platter of its own behind an item
    /// that holds a view, so the item draws the window's one green tint itself, as high as the toolbar lets it be.
    override package func draw(_ dirtyRect: NSRect) {
        let height = min(bounds.height, Self.height)
        let capsule = NSRect(x: bounds.minX, y: bounds.midY - height / 2, width: bounds.width, height: height)
        FabricColor.color(.callActive).setFill()
        NSBezierPath(roundedRect: capsule, xRadius: height / 2, yRadius: height / 2).fill()
        super.draw(dirtyRect)
    }

    /// The glyph, the label and the padding, 28 pt high.
    override package var intrinsicContentSize: NSSize {
        NSSize(width: width(), height: Self.height)
    }

    /// The label's font: 13 pt Semibold with tabular digits, so the duration keeps its width as it ticks.
    private static var font: NSFont {
        FabricFont.font(size: 13, weight: .semibold, design: .monospacedDigits)
    }

    /// The width of the padding, the glyph, the space and the label.
    private func width() -> CGFloat {
        let label = ((content?.title ?? "") as NSString).size(withAttributes: [.font: Self.font]).width
        return (Self.padding * 2 + (image?.size.width ?? 14) + Self.spacing + label).rounded(.up)
    }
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

    /// A Join item for `purpose`, `enablement`.
    package init(purpose: JoinPurpose, enablement: ItemEnablement) {
        self.purpose = purpose
        self.enablement = enablement
    }
}

/// What the Join state does.
nonisolated package enum JoinPurpose: Sendable, Hashable {
    /// Answers the call ringing for the user, as the ring mirror's Accept does.
    case answer
    /// Brings the call window forward, as Window › Call Window does.
    case showCall
}
