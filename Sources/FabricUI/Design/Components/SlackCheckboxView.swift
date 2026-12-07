package import AppKit
internal import FabricComponents

/// Slack's checkbox on its pages (the Drafts & sent page's Edit mode, the reference Slack, 2026-12-05): the 13 pt box its
/// `c-input_checkbox` leaves to the browser's dark form control, a 1 pt `checkboxEdge` round `checkboxFill` with 2 pt
/// corners, and checked the `checkboxChecked` box under a `checkboxMark` tick, `checkboxCheckedHover` under the pointer.
/// It only draws: the row or bar holding it takes the click and tells VoiceOver what it chooses.
///
/// ```swift
/// let box = SlackCheckboxView()
/// box.checked = chosen
/// ```
package final class SlackCheckboxView: NSView {
    /// The box's side.
    package static let side: CGFloat = 13
    /// The corners.
    private static let radius: CGFloat = 2

    /// Whether the box is ticked.
    package var checked = false {
        didSet { if checked != oldValue { needsDisplay = true } }
    }

    /// Whether the pointer is over the box.
    private var hovered = false {
        didSet { if hovered != oldValue { needsDisplay = true } }
    }

    /// An unticked box.
    package init() {
        super.init(frame: NSRect(x: 0, y: 0, width: Self.side, height: Self.side))
        setAccessibilityElement(false)
        // The box takes no click, so it follows the pointer with a tracking area of its own.
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self))
    }

    /// The pointer came over the box.
    override package func mouseEntered(with event: NSEvent) {
        hovered = true
    }

    /// The pointer left the box.
    override package func mouseExited(with event: NSEvent) {
        hovered = false
    }

    /// Views are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// Top-left coordinates, as the tick is stated.
    override package var isFlipped: Bool {
        true
    }

    /// The box's size.
    override package var intrinsicContentSize: NSSize {
        NSSize(width: Self.side, height: Self.side)
    }

    /// Clicks fall through to the row or bar holding the box.
    override package func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    /// The edge round the box, or the ticked box.
    override package func draw(_ dirtyRect: NSRect) {
        Self.drawBox(at: .zero, checked: checked, hovered: hovered, in: DesignAppearance(effectiveAppearance))
    }

    /// Draws the box with its top-leading corner at `origin` of a flipped view.
    private static func drawBox(at origin: CGPoint, checked: Bool, hovered: Bool, in appearance: DesignAppearance) {
        let box = NSRect(origin: origin, size: NSSize(width: side, height: side))
        let outer = NSBezierPath(roundedRect: box, xRadius: radius, yRadius: radius)
        guard !checked else {
            FabricColor.resolved(hovered ? .checkboxCheckedHover : .checkboxChecked, in: appearance).color.setFill()
            outer.fill()
            let tick = NSBezierPath()
            tick.move(to: NSPoint(x: box.minX + box.width * 0.2, y: box.minY + box.height * 0.5))
            tick.line(to: NSPoint(x: box.minX + box.width * 0.4, y: box.minY + box.height * 0.7))
            tick.line(to: NSPoint(x: box.minX + box.width * 0.8, y: box.minY + box.height * 0.2))
            tick.lineWidth = box.height * 0.16
            FabricColor.resolved(.checkboxMark, in: appearance).color.setStroke()
            tick.stroke()
            return
        }
        FabricColor.resolved(.checkboxEdge, in: appearance).color.setFill()
        outer.fill()
        FabricColor.resolved(.checkboxFill, in: appearance).color.setFill()
        NSBezierPath(roundedRect: box.insetBy(dx: 1, dy: 1), xRadius: radius - 1, yRadius: radius - 1).fill()
    }

    /// The box as a menu row's symbol, as Slack's filter menus show it: at the leading edge of a symbol-wide image as
    /// tall as the box, drawn in the appearance it is drawn in.
    package static func menuImage(checked: Bool) -> NSImage {
        NSImage(size: NSSize(width: AppKitMenuCardSurface.symbolSide, height: side), flipped: true) { _ in
            drawBox(at: .zero, checked: checked, hovered: false, in: DesignAppearance(NSAppearance.currentDrawing()))
            return true
        }
    }

    /// Redraws in the new appearance.
    override package func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }
}
