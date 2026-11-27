package import AppKit

/// The hover bar of a conversation card (DESIGN.md C51, message actions, `message-actions/001`, `006`,
/// `messages/003`): one 40 pt Liquid Glass bar filled with the card's surface (solid, as Slack's: V2N-21), a rectangle
/// with 6 pt corners and a 1 pt `hairline` edge, holding
/// 32 pt cells with 15 pt symbols, floating over the hovered or keyboard-selected message: the recent emoji, a
/// separator, then cells in reading order, Add Reaction, Reply in Thread and Forward, then Reply (Matrix's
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

    /// The host's localized title, hint, and prepared symbol for a cell.
    package struct CellContent {
        /// What the control says to VoiceOver.
        let name: String
        /// The pointer hint, when it differs from the accessible title.
        let hint: String?
        /// The control's icon.
        let image: NSImage?

        /// The localized content for one control.
        package init(_ name: String, hint: String? = nil, image: NSImage? = nil) {
            self.name = name
            self.hint = hint
            self.image = image
        }
    }

    /// The bar's height.
    package static let height = HoverBarMetrics.height
    /// A cell's side.
    package static let cellSide = HoverBarMetrics.cell
    /// A separator's height.
    package static let separatorHeight = HoverBarMetrics.separatorHeight
    /// The space either side of a separator.
    package static let separatorSpace = HoverBarMetrics.separatorSpace
    /// The bar's inset around its cells.
    package static let inset: CGFloat = (height - cellSide) / 2
    /// The bar's corner radius (`message-actions/001`: about 6 pt), a rectangle, not a capsule's.
    package static let cornerRadius = HoverBarMetrics.radius

    /// Where a pressed cell goes, with the cell's view to anchor a menu or popover to.
    package var onCell: (Cell, NSView) -> Void = { _, _ in }
    /// Called when the pointer enters or leaves the bar, with where, in window coordinates.
    package var onPointer: (PointerMove, CGPoint) -> Void = { _, _ in }
    /// The bar's tracking area.
    private var tracking: NSTrackingArea?
    /// The glass bar.
    private let glass = NSGlassEffectView()
    /// The cells' container inside the glass.
    private let content: HoverBarContent
    /// Builds the host-specific labels and symbols.
    private let cellContent: (Cell) -> CellContent
    /// The colour for a cell's hovered face.
    private let hoverInk: NSColor
    /// The colour for a cell's pressed face and the bar outline.
    private let edgeInk: NSColor
    /// The ink and font for cell labels.
    private let labelInk: NSColor
    /// The emoji font applied to the recent reactions.
    private let emojiFont: NSFont
    /// Sets up the host's pointer and keyboard behavior.
    package var installOnButton: (NSButton) -> AnyObject? = { _ in nil }
    /// Returns the view reached by a click in the host window.
    package var hitAt: (CGPoint) -> NSView? = { _ in nil }
    /// Where the pointer is in the bar's window now (window coordinates), nil when it is not over the window.
    package var pointerInWindow: () -> CGPoint? = { nil }
    /// Informs the host when a pointer change invalidates a look.
    package var onLookChange: () -> Void = {}

    /// The cells shown, in order.
    package private(set) var cells: [Cell] = []
    /// The cells that are disabled.
    package private(set) var disabled: Set<Cell> = []
    /// The cell buttons.
    private var buttons: [HoverCellButton] = []
    /// Where the separators sit.
    private var separators: [CGFloat] = []

    /// An empty bar.
    package init(
        title: String, ink: NSColor, hoverInk: NSColor, edgeInk: NSColor, surface: NSColor, emojiFont: NSFont,
        cellContent: @escaping (Cell) -> CellContent
    ) {
        labelInk = ink
        self.hoverInk = hoverInk
        self.edgeInk = edgeInk
        self.emojiFont = emojiFont
        self.cellContent = cellContent
        content = HoverBarContent(edgeInk: edgeInk, surface: surface)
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
        setAccessibilityLabel(title)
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
        return inset * 2 + CGFloat(cells.count) * cellSide + CGFloat(separators) * (separatorSpace * 2 + HoverBarMetrics.stroke)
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
                let button = HoverCellButton(
                    cell: cell, content: cellContent(cell), ink: labelInk, hoverInk: hoverInk, edgeInk: edgeInk, emojiFont: emojiFont)
                button.hostInstallation = installOnButton(button)
                button.onLookChange = onLookChange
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
                x += Self.separatorSpace * 2 + HoverBarMetrics.stroke
            }
            button.frame = CGRect(x: x, y: (bounds.height - Self.cellSide) / 2, width: Self.cellSide, height: Self.cellSide)
            x += Self.cellSide
        }
        content.separators = separators
        content.needsDisplay = true
    }

    /// Tracks the pointer leaving the bar. A bar that appears or moves under a pointer already over it is told so
    /// (`assumeInside`): AppKit otherwise reports neither the entry nor the exit, and the transcript, which read the
    /// pointer as over the bar, kept the bar after the pointer left (V2N-23, K27 1127-115352-8f60).
    override package func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking {
            removeTrackingArea(tracking)
        }
        let inside = pointerInWindow().map { bounds.contains(convert($0, from: nil)) } ?? false
        let options: NSTrackingArea.Options = inside
            ? [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect, .assumeInside]
            : [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect]
        let area = NSTrackingArea(rect: bounds, options: options, owner: self)
        addTrackingArea(area)
        tracking = area
    }

    /// The pointer is at `point` (window coordinates), or nowhere over the bar with nil: each cell draws its hover fill
    /// only where the pointer is over it and a click would reach it, so a cell the bar moved away from under a still
    /// pointer drops its fill, which its tracking area would only do at the pointer's next move. One hit test for all the
    /// cells.
    package func pointerIsAt(_ point: CGPoint?) {
        let hit = point.flatMap(hitAt)
        for button in buttons {
            button.setPointerOver(hit.map { $0.isDescendant(of: button) } ?? false)
        }
    }

    /// Shows the strip and fades its first appearance using the host's motion duration.
    package func reveal(fade: TimeInterval) {
        let wasHidden = isHidden
        isHidden = false
        guard wasHidden, fade > 0 else { return }
        wantsLayer = true
        let transition = CABasicAnimation(keyPath: "opacity")
        transition.fromValue = 0
        transition.toValue = 1
        transition.duration = fade
        transition.timingFunction = CAMediaTimingFunction(name: .easeOut)
        layer?.add(transition, forKey: "fabric.message-actions.appear")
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

    /// The native ink used on the glass edge and separators.
    private let edgeInk: NSColor
    /// The card's surface, filling the bar inside its edge so nothing under it shows through (V2N-21).
    private let surface: NSColor

    /// The glass content, its border colour and its fill.
    init(edgeInk: NSColor, surface: NSColor) {
        self.edgeInk = edgeInk
        self.surface = surface
        super.init(frame: .zero)
    }

    /// The glass content is built in code.
    required init?(coder: NSCoder) { nil }

    /// The fill, the separators and the edge. The bar fills its shape with the card's surface, as Slack's bar is solid:
    /// over a narrow window it lies on the words of the message above, which showed between its cells through the glass
    /// alone and left two rows unreadable (V2N-21).
    override func draw(_ dirtyRect: NSRect) {
        let radius = TimelineHoverBar.cornerRadius
        surface.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius).fill()
        edgeInk.setFill()
        let height = TimelineHoverBar.separatorHeight
        for x in separators {
            CGRect(x: x, y: (bounds.height - height) / 2, width: HoverBarMetrics.stroke, height: height).fill()
        }
        let halfStroke = HoverBarMetrics.stroke / 2
        let edge = NSBezierPath(roundedRect: bounds.insetBy(dx: halfStroke, dy: halfStroke), xRadius: radius - halfStroke, yRadius: radius - halfStroke)
        edge.lineWidth = HoverBarMetrics.stroke
        edgeInk.setStroke()
        edge.stroke()
    }
}

/// One cell: a borderless 32 pt button with a 15 pt symbol in `labelColor`, or an emoji, with Slack's rounded-square
/// hover and pressed fill, 2 pt inside the cell with 6 pt corners (`message-actions/007`).
package final class HoverCellButton: ActionButtonView {
    /// The cell.
    package let barCell: TimelineHoverBar.Cell
    /// Whether the cell draws the pressed fill at rest (an emoji the account already gave).
    package fileprivate(set) var isPressedLook = false {
        didSet { needsDisplay = true }
    }
    /// Whether the pointer is over the cell.
    package private(set) var hovering = false
    /// The hover tracking area.
    private var tracking: NSTrackingArea?

    /// The attached keyboard and pointer policy, retained while the button is present.
    var hostInstallation: AnyObject?
    /// The host's redraw counter follows changes in the cell's hover state.
    var onLookChange: () -> Void = {}
    /// The ink for the hover fill.
    private let hoverInk: NSColor
    /// The ink for the pressed fill.
    private let edgeInk: NSColor

    /// A cell with the prepared title, image and appearance.
    init(cell: TimelineHoverBar.Cell, content: TimelineHoverBar.CellContent, ink: NSColor, hoverInk: NSColor, edgeInk: NSColor, emojiFont: NSFont) {
        barCell = cell
        self.hoverInk = hoverInk
        self.edgeInk = edgeInk
        super.init(frame: .zero)
        identifier = NSUserInterfaceItemIdentifier("fabric.part.hover-cell")
        isBordered = false
        title = ""
        if case .emoji(let key) = cell {
            attributedTitle = NSAttributedString(string: key, attributes: [.font: emojiFont])
            imagePosition = .noImage
        } else {
            image = content.image
            imagePosition = .imageOnly
        }
        toolTip = content.hint ?? content.name
        contentTintColor = ink
        setAccessibilityLabel(content.name)
        self.cell?.setAccessibilityLabel(content.name)
    }

    /// Views are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// A quick reaction on the bar over a message sends the reaction, which everyone in the room sees: its first click
    /// only brings the window forward, as a reaction pill's does. The bar's other cells only open something (the emoji
    /// picker, the reply, the thread, Forward's chooser, the message menu) and take it.
    package override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        if case .emoji = barCell {
            return false
        }
        return true
    }

    /// The hover or pressed fill under the symbol.
    package override func draw(_ dirtyRect: NSRect) {
        if hovering || isPressedLook || isHighlighted {
            let radius = HoverBarMetrics.radius
            let fill = bounds.insetBy(dx: HoverBarMetrics.hoverInset, dy: HoverBarMetrics.hoverInset)
            (isHighlighted || isPressedLook ? edgeInk : hoverInk).setFill()
            NSBezierPath(roundedRect: fill, xRadius: radius, yRadius: radius).fill()
        }
        super.draw(dirtyRect)
    }

    /// Tracks the pointer for the hover fill.
    package override func updateTrackingAreas() {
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
        onLookChange()
        needsDisplay = true
    }

    /// The pointer entered.
    package override func mouseEntered(with event: NSEvent) {
        hovering = true
        needsDisplay = true
    }

    /// The pointer left.
    package override func mouseExited(with event: NSEvent) {
        hovering = false
        needsDisplay = true
    }
}
