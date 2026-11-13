package import AppKit
internal import FabricStrings

/// The hover bar of a conversation card (DESIGN.md C51, Slack's message actions, `message-actions/001`, `006`,
/// `messages/003`): one 40 pt Liquid Glass bar, Slack's rectangle with 6 pt corners and a 1 pt `hairline` edge, holding
/// 32 pt cells with 15 pt symbols, floating over the hovered or keyboard-selected message: the recent emoji, a
/// separator, then Slack's cells in Slack's places, Add Reaction, Reply in Thread and Forward, then Reply (Matrix's
/// rich reply, in the place of Slack's Save, which Matrix has no counterpart of) and More, Slack's upright ⋮ with no
/// separator before it. Actions the row does not offer are absent, not disabled; while the room's facts are unknown the
/// cells that need them are disabled.
///
/// The timeline owns one bar (one per card) and places it 18 pt above the row's top, 18 pt inside the card's trailing
/// edge, so it covers the row's own top padding and the previous row's bottom, never text. Its whole area belongs to its
/// row: the pointer over the part above the row's top keeps the bar and its row hovered, as Slack's does. Every cell is also an item of
/// the message menu and a custom action of the row, so the bar is a shortcut, never the only way.
///
/// The bar is the card's floating-controls view of its glass (DESIGN.md 2.9.2, 5.5): it floats over the rows, outside
/// the card's document view, and names the `floating-controls` region through its identifier, so its one glass shape
/// sits in a glass host and never in the card's content.
package final class TimelineHoverBar: NSView {
    /// The bar's identifier: the `floating-controls` glass host (`fabric.design.<region>`) and the `hover-bar` part the
    /// geometry check measures (`fabric.part.<part>`).
    package static let identifier = NSUserInterfaceItemIdentifier("fabric.design.floating-controls fabric.part.hover-bar")

    /// The pointer entering or leaving the bar.
    package enum PointerMove: Sendable {
        /// It entered.
        case entered
        /// It left.
        case left
    }

    /// The cells' actions, in the bar's order.
    nonisolated package enum Cell: Hashable, Sendable {
        /// React with this recent emoji.
        case emoji(String)
        /// Open the reaction picker.
        case addReaction
        /// Reply.
        case reply
        /// Reply in Thread.
        case replyInThread
        /// Forward… to another conversation (DESIGN.md 3.8.5).
        case forward
        /// Open the message menu.
        case more
    }

    /// The bar's height.
    package static let height = MetricToken.hoverBar.numbers[0]
    /// A cell's side.
    package static let cellSide = MetricToken.hoverBar.numbers[1]
    /// A separator's height.
    package static let separatorHeight = MetricToken.hoverBar.numbers[3]
    /// The space either side of a separator.
    package static let separatorSpace: CGFloat = 4
    /// The bar's inset around its cells.
    package static let inset: CGFloat = (height - cellSide) / 2
    /// The bar's corner radius (`message-actions/001`: about 6 pt), Slack's rectangle, not a capsule's.
    package static let cornerRadius: CGFloat = 6

    /// Where a pressed cell goes, with the cell's view to anchor a menu or popover to.
    package var onCell: (Cell, NSView) -> Void = { _, _ in }
    /// Called when the pointer enters or leaves the bar, with where, in window coordinates.
    package var onPointer: (PointerMove, CGPoint) -> Void = { _, _ in }
    /// The bar's tracking area.
    private var tracking: NSTrackingArea?
    /// The glass bar.
    private let glass = NSGlassEffectView()
    /// The cells' container inside the glass.
    private let content = HoverBarContent()
    /// The cells shown, in order.
    package private(set) var cells: [Cell] = []
    /// The cells that are disabled.
    package private(set) var disabled: Set<Cell> = []
    /// The cell buttons.
    private var buttons: [HoverCellButton] = []
    /// Where the separators sit.
    private var separators: [CGFloat] = []

    /// An empty bar.
    package init() {
        super.init(frame: .zero)
        identifier = Self.identifier
        glass.cornerRadius = Self.cornerRadius
        if #available(macOS 27.0, *) {
            glass.effectIsInteractive = true
        }
        glass.contentView = content
        addSubview(glass)
        setAccessibilityElement(true)
        setAccessibilityRole(.toolbar)
        setAccessibilityLabel(L10n.actionsMoreActions())
    }

    /// Views are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// The cell buttons (the row's accessibility children while the bar shows).
    package var cellButtons: [NSButton] {
        buttons
    }

    /// The bar's width for the cells shown.
    package var width: CGFloat {
        Self.width(of: cells)
    }

    /// The width of a bar of `cells`: the cells, the separator between the emoji and the actions, and the bar's inset.
    package static func width(of cells: [Cell]) -> CGFloat {
        let separators = separatorPositions(of: cells).count
        return inset * 2 + CGFloat(cells.count) * cellSide + CGFloat(separators) * (separatorSpace * 2 + 1)
    }

    /// The indices before which a separator sits: after the emoji, as Slack parts its one-click reactions from the
    /// actions; More follows the actions with none, as Slack's ⋮ does.
    package static func separatorPositions(of cells: [Cell]) -> [Int] {
        guard let firstAction = cells.firstIndex(where: { if case .emoji = $0 { false } else { true } }), firstAction > 0 else {
            return []
        }
        return [firstAction]
    }

    /// Shows `cells`, with `disabled` among them disabled and `selected` emoji drawn pressed (the account gave them). The
    /// cell buttons are built again only when the cells or the disabled ones change; which emoji draw pressed is set on
    /// every show, as the next message's bar usually has the same cells and its own reactions.
    package func show(_ cells: [Cell], disabled: Set<Cell>, selected: Set<String> = []) {
        if cells != self.cells || disabled != self.disabled {
            self.cells = cells
            self.disabled = disabled
            buttons.forEach { $0.removeFromSuperview() }
            buttons = cells.map { cell in
                let button = HoverCellButton(cell: cell)
                button.target = self
                button.action = #selector(pressed(_:))
                button.isEnabled = !disabled.contains(cell)
                content.addSubview(button)
                return button
            }
            needsLayout = true
        }
        for button in buttons {
            if case .emoji(let key) = button.barCell {
                button.isPressedLook = selected.contains(key)
            }
        }
    }

    /// Lays the cells and separators out in the capsule.
    override package func layout() {
        super.layout()
        glass.frame = bounds
        content.frame = glass.bounds
        let positions = Self.separatorPositions(of: cells)
        var x = Self.inset
        separators = []
        for (index, button) in buttons.enumerated() {
            if positions.contains(index) {
                separators.append(x + Self.separatorSpace)
                x += Self.separatorSpace * 2 + 1
            }
            button.frame = CGRect(x: x, y: (bounds.height - Self.cellSide) / 2, width: Self.cellSide, height: Self.cellSide)
            x += Self.cellSide
        }
        content.separators = separators
        content.needsDisplay = true
    }

    /// Tracks the pointer leaving the bar.
    override package func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking {
            removeTrackingArea(tracking)
        }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self)
        addTrackingArea(area)
        tracking = area
    }

    /// The pointer is at `point` (window coordinates), or nowhere over the bar with nil: each cell draws its hover fill
    /// only where the pointer is over it and a click would reach it, so a cell the bar moved away from under a still
    /// pointer drops its fill, which its tracking area would only do at the pointer's next move. One hit test for all the
    /// cells.
    package func pointerIsAt(_ point: CGPoint?) {
        let hit: NSView? =
            switch point.map(windowHit(at:)) {
            case .view(let view)?: view
            default: nil
            }
        for button in buttons {
            button.setPointerOver(hit.map { $0.isDescendant(of: button) } ?? false)
        }
    }

    /// Draws More pressed while its message menu shows, as Slack keeps its ⋮ pressed (`message-actions/015`).
    package func pressMore(_ pressed: Bool) {
        buttons.first { $0.barCell == .more }?.isPressedLook = pressed
    }

    /// Whether More draws pressed.
    package var isMorePressed: Bool {
        buttons.first { $0.barCell == .more }?.isPressedLook == true
    }

    /// The pointer entered the bar.
    override package func mouseEntered(with event: NSEvent) {
        onPointer(.entered, event.locationInWindow)
    }

    /// The pointer left the bar.
    override package func mouseExited(with event: NSEvent) {
        onPointer(.left, event.locationInWindow)
    }

    /// A cell was pressed.
    @objc private func pressed(_ sender: HoverCellButton) {
        onCell(sender.barCell, sender)
    }
}

/// The bar's content, on the glass: the cells, the vibrant separators between groups and the bar's 1 pt edge inside
/// its 6 pt corners (Slack's #DDDDDD light, #3A3D42 dark: `hairline`). The edge is the glass's content, as the cells
/// are, so it draws over the glass on screen and in a render alike.
final class HoverBarContent: NSView {
    /// The separators' x positions.
    var separators: [CGFloat] = []

    /// The separators and the edge.
    override func draw(_ dirtyRect: NSRect) {
        FabricColor.color(.hairline).setFill()
        let height = TimelineHoverBar.separatorHeight
        for x in separators {
            CGRect(x: x, y: (bounds.height - height) / 2, width: 1, height: height).fill()
        }
        let radius = TimelineHoverBar.cornerRadius
        let edge = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: radius - 0.5, yRadius: radius - 0.5)
        edge.lineWidth = 1
        FabricColor.color(.hairline).setStroke()
        edge.stroke()
    }
}

/// One cell: a borderless 32 pt button with a 15 pt symbol in `labelColor`, or an emoji, with Slack's rounded-square
/// hover and pressed fill, 2 pt inside the cell with 6 pt corners (`message-actions/007`).
final class HoverCellButton: KeyStopButton {
    /// The cell.
    let barCell: TimelineHoverBar.Cell
    /// Whether the cell draws the pressed fill at rest (an emoji the account already gave).
    var isPressedLook = false {
        didSet { needsDisplay = true }
    }
    /// Whether the pointer is over the cell.
    private(set) var hovering = false
    /// The hover tracking area.
    private var tracking: NSTrackingArea?

    /// A cell of `cell`.
    init(cell: TimelineHoverBar.Cell) {
        barCell = cell
        super.init(frame: .zero)
        identifier = NSUserInterfaceItemIdentifier("fabric.part.hover-cell")
        isBordered = false
        imagePosition = .imageOnly
        title = ""
        let name: String
        switch cell {
        case .emoji(let key):
            attributedTitle = NSAttributedString(string: key, attributes: [.font: FabricFont.font(size: 16, weight: .regular, design: .standard)])
            imagePosition = .noImage
            name = L10n.actionsReactWith(key: key)
        case .addReaction:
            image = FabricSymbol.image(SymbolUse(.fabricFaceSmilingBadgePlus, 15))
            name = L10n.actionsAddReaction()
            toolTip = L10n.actionsTooltipWithKeys(action: name, keys: "⌘T")
        case .reply:
            image = FabricSymbol.image(SymbolUse(.arrowshapeTurnUpLeft, 15))
            name = L10n.actionReply()
            toolTip = L10n.actionsTooltipWithKeys(action: name, keys: "⌘R")
        case .replyInThread:
            image = FabricSymbol.image(SymbolUse(.textBubble, 15))
            name = L10n.actionReplyInThread()
            toolTip = L10n.actionsTooltipWithKeys(action: name, keys: "⇧⌘R")
        case .forward:
            image = FabricSymbol.image(SymbolUse(.arrowshapeTurnUpRight, 15))
            name = L10n.actionsMenuForward()
        case .more:
            // Slack's ⋮: the ellipsis turned upright (SF Symbols has no vertical ellipsis).
            image = FabricSymbol.image(SymbolUse(.ellipsis, 15)).map(CallControlCircle.upright)
            name = L10n.actionsMoreActions()
        }
        if toolTip == nil {
            toolTip = name
        }
        contentTintColor = FabricColor.color(.glassLabel)
        setVoiceOverLabel(name)
        /* The cell is the element VoiceOver reads. Over a system symbol it falls back to the symbol's own description,
           but a custom symbol (Add Reaction's) has none, and the control's label does not reach the cell. */
        self.cell?.setAccessibilityLabel(name)
    }

    /// Views are built in code only.
    required init?(coder: NSCoder) {
        nil
    }

    /// The hover or pressed fill under the symbol.
    override func draw(_ dirtyRect: NSRect) {
        if hovering || isPressedLook || isHighlighted {
            let radius = FabricMetric[.hoverCellRadius]
            let fill = bounds.insetBy(dx: 2, dy: 2)
            FabricColor.color(isHighlighted || isPressedLook ? .hairline : .rowHover).setFill()
            NSBezierPath(roundedRect: fill, xRadius: radius, yRadius: radius).fill()
        }
        super.draw(dirtyRect)
    }

    /// Tracks the pointer for the hover fill.
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking {
            removeTrackingArea(tracking)
        }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self)
        addTrackingArea(area)
        tracking = area
    }

    /// Draws the hover fill or not, as the pointer is over the cell or not; nothing redraws when that did not change.
    func setPointerOver(_ over: Bool) {
        guard over != hovering else {
            return
        }
        hovering = over
        HoverWork.lookChanges += 1
        needsDisplay = true
    }

    /// The pointer entered.
    override func mouseEntered(with event: NSEvent) {
        hovering = true
        needsDisplay = true
    }

    /// The pointer left.
    override func mouseExited(with event: NSEvent) {
        hovering = false
        needsDisplay = true
    }
}
