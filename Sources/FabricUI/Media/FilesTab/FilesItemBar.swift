package import AppKit
package import FabricCore
package import FabricPresentation
internal import FabricStrings

/// An action of the Files tab's hover bar (`channel-header/034`: download, share, info, more), in the bar's order.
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
        case .save: SymbolUse(.squareAndArrowDown, 15)
        case .forward: SymbolUse(.arrowshapeTurnUpRight, 15)
        case .showInConversation: SymbolUse(.infoCircle, 15)
        case .more: SymbolUse(.ellipsis, 15)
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
package final class FilesItemBar: NSView {
    /// The bar's height.
    static let height = MetricToken.hoverBar.numbers[0]
    /// A button's side.
    static let cellSide = MetricToken.hoverBar.numbers[1]
    /// The space around the buttons.
    static let inset = (height - cellSide) / 2

    /// The glass.
    private let glass = NSGlassEffectView()
    /// The edge drawn over the glass.
    private let edge = FilesBarEdge()
    /// The buttons, in the bar's order.
    package private(set) var buttons: [FilesBarButton] = []
    /// Hears a pressed action, with its button to anchor a menu to.
    var onAction: (FilesItemAction, NSView) -> Void = { _, _ in }
    /// Hears one of the buttons gain or lose the keyboard focus.
    var onFocusChange: () -> Void = {}

    /// An empty bar.
    init() {
        super.init(frame: .zero)
        glass.cornerRadius = 6
        glass.contentView = edge
        addSubview(glass)
        setAccessibilityElement(true)
        setAccessibilityRole(.toolbar)
        setAccessibilityLabel(L10n.actionsMoreActions())
    }

    /// Views are built in code only.
    required init?(coder: NSCoder) {
        nil
    }

    /// The actions shown.
    package var actions: [FilesItemAction] {
        buttons.map(\.barAction)
    }

    /// The bar's width for its buttons.
    var width: CGFloat {
        Self.width(for: buttons.count)
    }

    /// The bar's width for a given number of actions, including both outer insets.
    static func width(for count: Int) -> CGFloat {
        inset * 2 + CGFloat(count) * cellSide
    }

    /// Shows `actions`; the buttons are built again only when they change.
    func show(_ actions: [FilesItemAction]) {
        guard actions != self.actions else {
            return
        }
        buttons.forEach { $0.removeFromSuperview() }
        buttons = actions.map { action in
            let button = FilesBarButton(action: action)
            button.target = self
            button.action = #selector(pressed(_:))
            button.onFocusChange = { [weak self] in self?.onFocusChange() }
            edge.addSubview(button)
            return button
        }
        needsLayout = true
    }

    /// Lights the button of `action`, and no other.
    func light(_ action: FilesItemAction?) {
        for button in buttons {
            button.lit = button.barAction == action
        }
    }

    /// The action of the button under `point` (in the bar's coordinates), if any.
    func action(at point: CGPoint) -> FilesItemAction? {
        buttons.first { $0.frame.contains(edge.convert(point, from: self)) }?.barAction
    }

    /// Places the glass and the buttons.
    override package func layout() {
        super.layout()
        glass.frame = bounds
        edge.frame = glass.bounds
        for (index, button) in buttons.enumerated() {
            button.frame = CGRect(x: Self.inset + CGFloat(index) * Self.cellSide, y: Self.inset, width: Self.cellSide, height: Self.cellSide)
        }
    }

    /// The buttons are the bar's accessibility children.
    override package func accessibilityChildren() -> [Any]? {
        buttons
    }

    /// A button was pressed.
    @objc private func pressed(_ sender: FilesBarButton) {
        onAction(sender.barAction, sender)
    }
}

/// The bar's hairline edge, drawn over the glass.
private final class FilesBarEdge: NSView {
    /// The edge.
    override func draw(_ dirtyRect: NSRect) {
        let edge = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 5.5, yRadius: 5.5)
        edge.lineWidth = 1
        FabricColor.color(.hairline).setStroke()
        edge.stroke()
    }
}

/// One button of the bar: a borderless 32 pt button with a 15 pt symbol (the pointing hand, as every key-stop control),
/// Slack's grey plate while lit and a darker one while pressed, 2 pt inside the button with the hover cell's radius.
package final class FilesBarButton: KeyStopButton {
    /// The action.
    package let barAction: FilesItemAction
    /// Hears the button gain or lose the keyboard focus.
    var onFocusChange: () -> Void = {}
    /// Whether the grid's hover is on the button.
    package var lit = false {
        didSet {
            if lit != oldValue {
                needsDisplay = true
            }
        }
    }

    /// A button of `action`.
    init(action: FilesItemAction) {
        barAction = action
        super.init(frame: .zero)
        isBordered = false
        imagePosition = .imageOnly
        title = ""
        let image = FabricSymbol.image(action.symbol)
        self.image = action == .more ? image.map(CallControlCircle.upright) : image
        contentTintColor = FabricColor.color(.glassLabel)
        toolTip = action.name
        setVoiceOverLabel(action.name)
        cell?.setAccessibilityLabel(action.name)
    }

    /// Views are built in code only.
    required init?(coder: NSCoder) {
        nil
    }

    /// Tab and ⇧Tab move along the window's key-view loop from this button. Left to the responder chain they would reach
    /// the grid around the bar, which moves on from itself, back onto the bar's first button.
    override package func keyDown(with event: NSEvent) {
        guard let direction = ShellWindow.tabDirection(of: event), let window = FormKit.window(of: self) else {
            super.keyDown(with: event)
            return
        }
        switch direction {
        case .forward: window.selectKeyView(following: self)
        case .backward: window.selectKeyView(preceding: self)
        }
    }

    /// Gains the focus, which keeps its bar shown (`FilesTabViewController`).
    override package func becomeFirstResponder() -> Bool {
        let became = super.becomeFirstResponder()
        if became {
            onFocusChange()
        }
        return became
    }

    /// Loses the focus.
    override package func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder()
        if resigned {
            onFocusChange()
        }
        return resigned
    }

    /// The plate under the symbol: `rowHover` while lit, `hairline` while pressed.
    override package func draw(_ dirtyRect: NSRect) {
        if lit || isHighlighted {
            let radius = FabricMetric[.hoverCellRadius]
            FabricColor.color(isHighlighted ? .hairline : .rowHover).setFill()
            NSBezierPath(roundedRect: bounds.insetBy(dx: 2, dy: 2), xRadius: radius, yRadius: radius).fill()
        }
        super.draw(dirtyRect)
    }
}
