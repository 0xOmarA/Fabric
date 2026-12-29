package import AppKit

/// The hover bar of a conversation card (DESIGN.md C51, message actions, `message-actions/001`, `006`,
/// `messages/003`): one 40 pt bar filled with the card's surface (solid, as Slack's: V2N-21), a rectangle
/// with Slack's 12 pt corners and a 1 pt edge in its ring's colour (the reference Slack, 2026-12-05), holding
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
/// The bar is the card's floating-controls view (DESIGN.md 2.9.2, 5.5): it floats over the rows, outside the card's
/// document view, and names the `floating-controls` region through its identifier. It is solid and flat, as Slack's bar
/// is: no glass, whose rim and sheen Slack's bar has none of.
package final class TimelineHoverBar: ProgrammaticView {
    /// The bar's identifier: the `floating-controls` region (`fabric.design.<region>`) and the `hover-bar` part the
    /// geometry check measures (`fabric.part.<part>`).
    package static let identifier = NSUserInterfaceItemIdentifier("fabric.design.floating-controls fabric.part.hover-bar")

    /// The pointer entering or leaving the bar.
    package enum PointerMove: Sendable {
        case entered
        case left
    }

    /// The cells' actions, in the bar's order.
    nonisolated package enum Cell: Hashable, Sendable {
        /// React with this recent emoji.
        case emoji(String)
        /// Open the reaction picker.
        case addReaction
        case reply
        case replyInThread
        /// Forward… to another conversation (DESIGN.md 3.8.5).
        case forward
        /// Go to the message in its conversation (Slack's Open in channel, in its Threads view).
        case openInConversation
        /// Open the message's thread (Slack's View thread, in its Threads view).
        case viewThread
        /// Open a deleted root's thread (Slack's Reply to thread there).
        case replyToThread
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

    package static let height = HoverBarMetrics.height
    package static let cellSide = HoverBarMetrics.cell
    /// The height of a compact action in the window header.
    package static let minimumHeight = IconButtonShape.header.side
    package static let separatorHeight = HoverBarMetrics.separatorHeight
    /// The space either side of a separator.
    package static let separatorSpace = HoverBarMetrics.separatorSpace
    /// The bar's inset around its cells.
    package static let inset: CGFloat = (height - cellSide) / 2
    /// The bar's corner radius (Slack's 12 pt), a rectangle, not a capsule's.
    package static let cornerRadius = HoverBarMetrics.radius

    /// Where a pressed cell goes, with the cell's view to anchor a menu or popover to.
    package var onCell: (Cell, NSView) -> Void = { _, _ in }
    /// Called when the pointer enters or leaves the bar, with where, in window coordinates.
    package var onPointer: (PointerMove, CGPoint) -> Void = { _, _ in }
    private var tracking: NSTrackingArea?
    /// The cells' container, which draws the bar's fill and edge.
    private let content: HoverBarContent
    /// Builds the host-specific labels and symbols.
    private let cellContent: (Cell) -> CellContent
    /// The cells' glyph and plate colours: Slack's message action button.
    private let cellColours: IconButtonColours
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
    package private(set) var disabled: Set<Cell> = []
    /// The cell buttons, one for each of `cells`, in order.
    private var buttons: [IconButtonView] = []
    /// Where the separators sit.
    private var separators: [CGFloat] = []

    /// An empty bar.
    package init(
        title: String, cellColours: IconButtonColours, edgeInk: NSColor, surface: NSColor, emojiFont: NSFont,
        cellContent: @escaping (Cell) -> CellContent
    ) {
        self.cellColours = cellColours
        self.emojiFont = emojiFont
        self.cellContent = cellContent
        content = HoverBarContent(edgeInk: edgeInk, surface: surface)
        super.init(frame: .zero)
        identifier = Self.identifier
        addSubview(content)
        setAccessibilityElement(true)
        setAccessibilityRole(.toolbar)
        setAccessibilityLabel(title)
    }

    /// The cell buttons (the row's accessibility children while the bar shows).
    package var cellButtons: [NSButton] {
        buttons
    }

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
                let button = makeButton(cell)
                button.hostInstallation = installOnButton(button)
                button.target = self
                button.action = #selector(pressed(_:))
                button.isEnabled = !disabled.contains(cell)
                content.addSubview(button)
                return button
            }
            needsLayout = true
        }
        for (cell, button) in zip(self.cells, buttons) {
            if case .emoji(let key) = cell {
                button.isOn = selected.contains(key)
            }
        }
    }

    /// One cell: Slack's 32 pt message action (`c-message_actions__button`), a 15 pt symbol or an emoji on a plate with
    /// 8 pt corners, hovered where a click would reach it and drawn pressed while it is on (an emoji the account gave,
    /// More while its menu shows). A quick reaction sends what everyone in the room sees, so its first click only brings
    /// the window forward, as a reaction pill's does; the other cells only open something and take it.
    private func makeButton(_ cell: Cell) -> IconButtonView {
        let content = cellContent(cell)
        let button = IconButtonView(image: content.image, label: content.name, tooltip: content.hint, shape: .messageAction, colours: cellColours)
        button.identifier = NSUserInterfaceItemIdentifier("fabric.part.hover-cell")
        if case .emoji(let key) = cell {
            button.attributedTitle = NSAttributedString(string: key, attributes: [.font: emojiFont])
            button.imagePosition = .noImage
            button.reach = .shared
        } else {
            button.reach = .local
        }
        return button
    }

    /// The cell button of `cell`, if the bar shows it.
    package func button(for cell: Cell) -> IconButtonView? {
        cells.firstIndex(of: cell).map { buttons[$0] }
    }

    /// The cell whose button is `view` or holds it.
    package func cell(of view: NSView) -> Cell? {
        zip(cells, buttons).first { view === $0.1 || view.isDescendant(of: $0.1) }?.0
    }

    /// Lays the cells and separators out in the capsule.
    override package func layout() {
        super.layout()
        content.frame = bounds
        let positions = Self.separatorPositions(of: cells)
        var x = Self.inset
        let height = min(bounds.height, Self.cellSide)
        separators = []
        for (index, button) in buttons.enumerated() {
            if positions.contains(index) {
                separators.append(x + Self.separatorSpace)
                x += Self.separatorSpace * 2 + HoverBarMetrics.stroke
            }
            button.frame = CGRect(x: x, y: (bounds.height - height) / 2, width: Self.cellSide, height: height)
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
            ? [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect, .assumeInside]
            : [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect]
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
            let over = hit.map { $0.isDescendant(of: button) } ?? false
            if over != button.isHovered {
                onLookChange()
                button.setHovered(over)
            }
        }
    }

    private static let arrival = "fabric.message-actions.appear"

    /// Only the ink arrives progressively. The controls already belong to this
    /// message, including the part of the strip over the previous one.
    package func reveal(fade: TimeInterval) {
        let wasHidden = isHidden
        isHidden = false
        guard fade > 0 else {
            finishReveal()
            return
        }
        guard wasHidden else { return }
        wantsLayer = true
        let transition = CAKeyframeAnimation(keyPath: "opacity")
        transition.values = [0, 0, 1]
        transition.keyTimes = [0, 0.5, 1]
        transition.duration = fade
        transition.timingFunctions = [CAMediaTimingFunction(name: .linear), CAMediaTimingFunction(name: .easeOut)]
        ReachableHover.holdFirstFrame(transition)
        layer?.add(transition, forKey: Self.arrival)
    }

    /// Approaching the strip or opening its menu should expose the actions in full immediately.
    package func finishReveal() {
        layer?.removeAnimation(forKey: Self.arrival)
    }

    /// Draws More pressed while its message menu shows, as Slack keeps its ⋮ pressed (`message-actions/015`).
    package func pressMore(_ pressed: Bool) {
        if pressed { finishReveal() }
        button(for: .more)?.isOn = pressed
    }

    /// Whether More draws pressed.
    package var isMorePressed: Bool {
        button(for: .more)?.isOn == true
    }

    /// The pointer entered the bar: the cell under it shows its hover where a click would reach it.
    override package func mouseEntered(with event: NSEvent) {
        onPointer(.entered, event.locationInWindow)
        pointerIsAt(event.locationInWindow)
    }

    /// The pointer moved over the bar: the hover follows it from cell to cell.
    override package func mouseMoved(with event: NSEvent) {
        pointerIsAt(event.locationInWindow)
    }

    /// The pointer left the bar: no cell is hovered.
    override package func mouseExited(with event: NSEvent) {
        onPointer(.left, event.locationInWindow)
        pointerIsAt(nil)
    }

    /// A cell was pressed.
    @objc private func pressed(_ sender: IconButtonView) {
        if let cell = cell(of: sender) {
            onCell(cell, sender)
        }
    }
}

/// The bar's content: its fill, the cells, the separators between groups and the bar's 1 pt edge inside its 12 pt
/// corners (Slack's ring, its low foreground at 13%).
final class HoverBarContent: ProgrammaticView {
    /// The separators' x positions.
    var separators: [CGFloat] = []

    /// The ink of the edge and the separators.
    private let edgeInk: NSColor
    /// The card's surface, filling the bar inside its edge so nothing under it shows through (V2N-21).
    private let surface: NSColor

    /// The content, its border colour and its fill.
    init(edgeInk: NSColor, surface: NSColor) {
        self.edgeInk = edgeInk
        self.surface = surface
        super.init(frame: .zero)
    }

    /// The fill, the separators and the edge. The bar fills its shape with the card's surface, as Slack's bar is solid:
    /// over a narrow window it lies on the words of the message above, which must not show between its cells (V2N-21).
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
