package import AppKit
package import FabricComponents
package import FabricCore
package import FabricPresentation
internal import FabricStrings

/// An action of the Files tab's hover bar (`channel-header/034`: download, share, source message, more), in the bar's order.
package enum FilesItemAction: Sendable, Hashable, CaseIterable {
    /// Save… the original where the person chooses (3.26.3).
    case save
    /// Forward… to another conversation (3.8.5).
    case forward
    /// Show in Conversation: the message the file came from, in the transcript.
    case showInConversation
    /// The item's menu (`FilesMenuAction`), the same one its secondary click opens.
    case more

    /// The action's name, its tooltip and VoiceOver label.
    var name: String {
        switch self {
        case .save: L10n.filesTabSave()
        case .forward: L10n.actionsMenuForward()
        case .showInConversation: L10n.filesTabShowInConversation()
        case .more: L10n.actionsMoreActions()
        }
    }

    /// The bar's buttons: Forward… only while `canForward` (a conversation qualifies), the others always.
    package static func offered(canForward: Bool) -> [FilesItemAction] {
        allCases.filter { $0 != .forward || canForward }
    }

    /// The action's symbol.
    var symbol: SymbolUse {
        switch self {
        case .save: SymbolUse(.squareAndArrowDown, FileActionBarMetrics.glyphSize)
        case .forward: SymbolUse(.arrowshapeTurnUpRight, FileActionBarMetrics.glyphSize)
        case .showInConversation: SymbolUse(.textBubble, FileActionBarMetrics.glyphSize)
        case .more: SymbolUse(.ellipsis, FileActionBarMetrics.glyphSize)
        }
    }
}

/// An item of the Files tab's menu, which ⋯ on the bar and a secondary click on the item open and VoiceOver offers as
/// the item's actions, in the menu's order: the media menu's items (3.26.3) and the bar's, so nothing on the bar is
/// reachable by the pointer alone.
package enum FilesMenuAction: Sendable, Hashable, CaseIterable {
    /// Open in Quick Look over the tab's items, from this one (3.26.1).
    case openInQuickLook
    /// Save… the original through the save panel (3.26.3).
    case save
    /// Copy Image: images only (3.26.3).
    case copyImage
    /// Copy Link: the message's permalink, as the message menu's Copy Link writes it.
    case copyLink
    /// Forward… to another conversation, while one qualifies (3.8.5).
    case forward
    /// Show in Conversation: the message the file came from, in the transcript.
    case showInConversation

    /// Whether the action immediately uses the original's plaintext.
    var usesOriginal: Bool {
        self == .save || self == .copyImage
    }

    /// The item's title, and the VoiceOver action's name.
    package var name: String {
        switch self {
        case .openInQuickLook: L10n.filesTabOpenInQuickLook()
        case .save: L10n.filesTabSave()
        case .copyImage: L10n.filesTabCopyImage()
        case .copyLink: L10n.actionCopyLink()
        case .forward: L10n.actionsMenuForward()
        case .showInConversation: L10n.filesTabShowInConversation()
        }
    }

    /// The items offered for an entry of `kind`: Copy Image for an image alone, Forward… only while `canForward`, Open in
    /// Quick Look for a document alone (a photo or a video opens in the media viewer, never Quick Look: DESIGN.md C71).
    package static func offered(for kind: MediaKind, canForward: Bool) -> [FilesMenuAction] {
        allCases.filter { action in
            switch action {
            case .copyImage: kind == .image
            case .forward: canForward
            case .openInQuickLook: kind != .image && kind != .video
            case .save, .copyLink, .showInConversation: true
            }
        }
    }
}

/// What the hover of the Files tab's grid is on: an item, or one action of the bar the hovered item shows.
package enum FilesHoverTarget: Hashable, Sendable {
    /// A tile or a document row.
    case item(EventId)
    /// An action of that item's bar.
    case action(EventId, FilesItemAction)

    /// The item the target belongs to.
    var event: EventId {
        switch self {
        case .item(let event), .action(let event, _): event
        }
    }
}

/// The hover bar over a hovered tile or row: the timeline bar's look (DESIGN C51, `message-actions/001`), Slack's
/// rectangle of 6 pt corners on glass with a hairline edge, holding the actions the item can honour. Its buttons take no
/// tracking area of their own: the grid's one `HoverTracker` says which button is lit.
package final class FilesItemBar: FilesActionBar {
    /// The available native actions in reading order, one for each of `actions`.
    package private(set) var buttons: [IconButton] = []
    /// The actions shown.
    package private(set) var actions: [FilesItemAction] = []
    /// Hears a pressed action, with its button as the anchor.
    var onAction: (FilesItemAction, NSView) -> Void = { _, _ in }
    /// Hears one of the buttons gain or lose keyboard focus.
    var onFocusChange: () -> Void = {}

    /// The app's current toolbar roles.
    init() {
        super.init(label: L10n.actionsMoreActions()) {
            FabricColor.resolved(.hairline, in: DesignAppearance($0)).color
        }
    }

    /// The toolbar is built in code.
    package required init?(coder: NSCoder) { nil }

    /// Rebuilds controls only when the entry's actions change. Each is Slack's 32 pt message action, lit by the grid's
    /// hover (the grid's `HoverTracker` decides it), with the window's key-view loop for Tab and ⇧Tab.
    func show(_ actions: [FilesItemAction]) {
        guard actions != self.actions else { return }
        self.actions = actions
        buttons = actions.map { action in
            let image = FabricSymbol.image(action.symbol)
            let button = IconButton(
                image: action == .more ? image.map(CallControlCircle.upright) : image, tint: .messageActionGlyph, label: action.name,
                shape: .messageAction, hover: .host)
            button.tabsAlongKeyLoop = true
            button.target = self
            button.action = #selector(pressed(_:))
            button.focusChanged = { [weak self] _ in self?.onFocusChange() }
            return button
        }
        showControls(buttons)
    }

    /// The action of `button`, if it is one of the bar's.
    package func action(of button: NSView) -> FilesItemAction? {
        buttons.firstIndex { $0 === button }.map { actions[$0] }
    }

    /// The button of `action`, if the bar shows it.
    package func button(for action: FilesItemAction) -> IconButton? {
        actions.firstIndex(of: action).map { buttons[$0] }
    }

    /// Explains the wait on Save without rebuilding the other native controls.
    func applyOriginalAvailability(_ state: OriginalFileActionState) {
        guard let button = button(for: .save) else { return }
        let window = FormKit.window(of: button)
        let wasFocused = button.isEnabled && window?.firstResponder === button
        state.apply(to: button, title: FilesItemAction.save.name)
        if !state.enabled {
            button.setHovered(false, animated: false)
            if wasFocused, let window {
                let next = buttons.first { $0 !== button && $0.isEnabled && !$0.isHidden }
                if next.map({ window.makeFirstResponder($0) }) != true {
                    window.selectNextKeyView(button)
                }
            }
        }
    }

    /// Lights only the named action.
    func light(_ action: FilesItemAction?) {
        for (shown, button) in zip(actions, buttons) {
            button.setHovered(button.isEnabled && shown == action)
        }
    }

    /// The file action at a point, if it reaches a button.
    func action(at point: CGPoint) -> FilesItemAction? {
        control(at: point).flatMap { action(of: $0) }
    }

    /// Runs the native button's action.
    @objc private func pressed(_ sender: NSButton) {
        if let action = action(of: sender) {
            onAction(action, sender)
        }
    }
}
