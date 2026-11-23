public import AppKit

/// A native link target spanning the measured fragments of text rendered by a parent.
open class FragmentLinkControl: ActionButtonView {
    /// Space just outside the link's ink where its click still reaches the link.
    private static let reachInset: CGFloat = 2
    /// Radius of the native focus mask at each text fragment.
    private static let focusRadius: CGFloat = 2
    /// Text rectangles in the link's coordinates.
    package private(set) var rects: [CGRect] = []
    /// The same rectangles in the parent, whose coordinates AppKit uses for hit testing.
    package private(set) var rowRects: [CGRect] = []
    /// Whether the pointer reaches a link fragment.
    private var hovered = false
    /// Whether a native pointer press began on the link.
    private var pressed = false
    /// The parent applies the underline to the original formatted text.
    package var lookChanged: (Bool) -> Void = { _ in }

    /// Installs one accessible native link action on the named text.
    package init(text: String) {
        super.init(frame: .zero)
        reach = .local
        isBordered = false
        title = ""
        setButtonType(.momentaryChange)
        setAccessibilityRole(.link)
        cell?.setAccessibilityRole(.link)
        setAccessibilityLabel(text)
        cell?.setAccessibilityLabel(text)
    }

    /// Link targets arrive with the text fragments in code.
    public required init?(coder: NSCoder) { nil }

    /// Updates the native target alongside the parent’s text layout.
    package func showFragments(local: [CGRect], inParent: [CGRect]) {
        rects = local
        rowRects = inParent
    }

    /// Draws an underline while reached or pressed, where the parent paints the text.
    package var isUnderlined: Bool { hovered || pressed }

    /// Updates the underline without resizing the link.
    package func setFragmentHovered(_ flag: Bool) {
        guard hovered != flag else {
            return
        }
        hovered = flag
        lookChanged(isUnderlined)
    }

    /// Blank space between the lines is not a click target.
    override public func hitTest(_ point: CGPoint) -> NSView? {
        !isHidden && isEnabled && contains(point, in: rowRects) ? self : nil
    }

    /// A pointer press keeps the underline until the release.
    override public func mouseDown(with event: NSEvent) {
        guard isEnabled else {
            return
        }
        pressed = true
        lookChanged(isUnderlined)
    }

    /// Activates the native target only when the press still reaches one of the fragments.
    override public func mouseUp(with event: NSEvent) {
        guard pressed else {
            return
        }
        pressed = false
        lookChanged(isUnderlined)
        if isEnabled, contains(convert(event.locationInWindow, from: nil), in: rects) {
            performClick(nil)
        }
    }

    /// The link leaves its text drawing to the parent’s native label.
    override public func draw(_ dirtyRect: NSRect) {}

    /// Focus follows the text fragments.
    override public func drawFocusRingMask() {
        let radius = Self.focusRadius
        for rect in rects {
            NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
        }
    }

    /// AppKit centres focus on the range of the entire link.
    override public var focusRingMaskBounds: NSRect {
        rects.dropFirst().reduce(rects.first ?? .zero) { $0.union($1) }
    }

    /// The same slop is used by the down point and the release point.
    private func contains(_ point: CGPoint, in fragments: [CGRect]) -> Bool {
        fragments.contains { $0.insetBy(dx: -Self.reachInset, dy: -Self.reachInset).contains(point) }
    }
}
