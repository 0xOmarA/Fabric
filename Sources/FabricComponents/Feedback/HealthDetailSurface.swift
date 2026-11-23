package import AppKit

/// Fabric's own drawn card for the footer's "N more…" and Details… (DESIGN.md 3.20.2), in place of the system's popover:
/// Slack draws its own surfaces, a `cardBackground` card of radius 8 with a 1 pt `controlEdge` and `cardShadow`, 320 pt
/// wide, its leading edge 8 pt after the row it comes from and its bottom on the row's bottom, kept 8 pt inside the
/// window. It lies over the window's content in a clear layer that closes it on any click outside the card and on
/// Escape.
package final class HealthDetailSurface: NSView {
    /// The card's width.
    package static let width: CGFloat = 320
    /// The text's inset in a Details… card.
    package static let padding: CGFloat = 16
    /// The card's corner radius.
    package static let radius: CGFloat = 8
    /// The space between the card and the row, and the window's edges.
    package static let gap: CGFloat = 8

    /// The card.
    package let card = NSView()
    /// The content's clip, in the card's corners.
    private let clip = NSView()
    /// The content's controller, kept while the card shows.
    package let content: NSViewController
    /// Hears the card close.
    private let closed: (HealthDetailSurface) -> Void
    /// Resolves the surface's colours and shadow in the current appearance.
    private let look: (NSAppearance) -> Look
    /// Whether the card has closed.
    package private(set) var isClosed = false
    /// The window the card shows in, whose first responder it is while it shows.
    private weak var hostWindow: NSWindow?
    /// What had the keyboard before the card took it (the line's Details… pressed from the keyboard), given it back when
    /// the card closes, so the next Tab goes on from the footer line and VoiceOver's cursor is not left on nothing.
    private weak var returnTo: NSResponder?
    /// Whether the card's coordinates run down, as its host's do, so a point in the host is a point in the card's layer.
    private var runsDown = false
    /// The current press began on the dismissible backdrop.
    private var pressedOutside = false

    /// The host's direction of y.
    override package var isFlipped: Bool {
        runsDown
    }

    /// The colours and shadow already resolved by the host.
    package struct Look {
        /// The clipped card's background.
        package let fill: NSColor
        /// The single-point outer edge.
        package let edge: NSColor
        /// The card's shadow tone and shape, when enabled.
        package let shadow: (colour: NSColor, radius: CGFloat, y: CGFloat)?

        /// Supplies the current resolved surface colours.
        package init(fill: NSColor, edge: NSColor, shadow: (colour: NSColor, radius: CGFloat, y: CGFloat)? = nil) {
            self.fill = fill
            self.edge = edge
            self.shadow = shadow
        }
    }

    /// The measured outer rule.
    private static let edgeThickness: CGFloat = 1

    /// A card showing `content`'s view and speaking `label`; `closed` hears it go.
    package init(content: NSViewController, label: String, look: @escaping (NSAppearance) -> Look, closed: @escaping (HealthDetailSurface) -> Void) {
        self.content = content
        self.look = look
        self.closed = closed
        super.init(frame: .zero)
        card.wantsLayer = true
        clip.wantsLayer = true
        clip.layer?.masksToBounds = true
        clip.layer?.cornerRadius = Self.radius
        clip.layer?.cornerCurve = .continuous
        let view = content.view
        card.frame = CGRect(origin: .zero, size: CGSize(width: Self.width, height: view.frame.height))
        clip.frame = card.bounds
        clip.autoresizingMask = [.width, .height]
        view.frame = clip.bounds
        view.autoresizingMask = [.width]
        clip.addSubview(view)
        card.addSubview(clip)
        addSubview(card)
        card.setAccessibilityElement(true)
        card.setAccessibilityRole(.group)
        card.setAccessibilityLabel(label)
        setAccessibilityElement(false)
        paint()
    }

    /// Surfaces are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// Mounts over the content and owns Escape, outside clicks and the return focus.
    package func mount(in window: NSWindow, over host: NSView, beside anchor: CGRect, fallbackFocus: NSResponder? = nil) {
        hostWindow = window
        returnTo = Self.owner(of: window.firstResponder) ?? fallbackFocus
        runsDown = host.isFlipped
        frame = host.bounds
        autoresizingMask = [.width, .height]
        host.addSubview(self)
        place(beside: anchor)
        window.makeFirstResponder(self)
    }

    /// Places the card beside `anchor`, a rect in this view's coordinates: 8 pt after its trailing edge, its bottom on
    /// the anchor's bottom, kept 8 pt inside the bounds.
    private func place(beside anchor: CGRect) {
        let size = card.frame.size
        let x = min(anchor.maxX + Self.gap, bounds.width - size.width - Self.gap)
        let bottomAligned = isFlipped ? anchor.maxY - size.height : anchor.minY
        let y = min(max(bottomAligned, Self.gap), max(bounds.height - size.height - Self.gap, Self.gap))
        card.frame = CGRect(x: max(x, Self.gap), y: y, width: size.width, height: size.height)
    }

    /// Updates the card after its mounted body or anchor moved, without changing focus.
    package func follow(anchor: NSView) {
        card.frame.size.height = content.view.frame.height
        place(beside: convert(anchor.bounds, from: anchor))
    }

    /// Closes the card, once.
    package func close() {
        guard !isClosed else {
            return
        }
        isClosed = true
        if let hostWindow, ownsFocus(of: hostWindow.firstResponder) {
            // A view that left the window since cannot take the keyboard back; the window keeps it then.
            let back = returnTo.flatMap { responder -> NSResponder? in
                guard let view = responder as? NSView else {
                    return responder
                }
                guard let root = hostWindow.contentView, view.isDescendant(of: root),
                    !view.isHiddenOrHasHiddenAncestor, !view.isDescendant(of: self)
                else {
                    return nil
                }
                return view
            }
            hostWindow.makeFirstResponder(back)
        }
        removeFromSuperview()
        closed(self)
    }

    /// A body control or the backdrop may hold the key while the detail is open.
    private func ownsFocus(of responder: NSResponder?) -> Bool {
        responder === self || (Self.owner(of: responder) as? NSView)?.isDescendant(of: card) == true
    }

    /// The responder to give the keyboard back to for `responder`: a text field's, not the window's shared field editor
    /// it was editing through.
    private static func owner(of responder: NSResponder?) -> NSResponder? {
        if let editor = responder as? NSTextView, editor.isFieldEditor, let field = editor.delegate as? NSResponder {
            return field
        }
        return responder
    }

    /// Clicks on the card go to it; any other click lands here and closes it.
    override package func hitTest(_ point: NSPoint) -> NSView? {
        guard !isClosed else {
            return nil
        }
        // The layer fills its host from the host's origin in the host's direction, so the host's point is its own.
        let local = CGPoint(x: point.x - frame.minX, y: point.y - frame.minY)
        if card.frame.contains(local) {
            return super.hitTest(point)
        }
        return self
    }

    /// Records where a press starts without closing the card.
    override package func mouseDown(with event: NSEvent) {
        pressedOutside = !isClosed && !card.frame.contains(convert(event.locationInWindow, from: nil))
    }

    /// A completed outside click closes the card, while dragging back inside cancels the press.
    override package func mouseUp(with event: NSEvent) {
        let dismiss = pressedOutside && !card.frame.contains(convert(event.locationInWindow, from: nil))
        pressedOutside = false
        if dismiss {
            close()
        }
    }

    /// The card takes Escape.
    override package var acceptsFirstResponder: Bool {
        true
    }

    /// Escape closes the card.
    override package func cancelOperation(_ sender: Any?) {
        close()
    }

    /// The colours follow the appearance.
    override package func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        paint()
    }

    /// The card's fill, edge and shadow in the current appearance.
    private func paint() {
        guard let layer = card.layer else {
            return
        }
        let style = look(effectiveAppearance)
        layer.backgroundColor = style.fill.cgColor
        layer.cornerRadius = Self.radius
        layer.cornerCurve = .continuous
        layer.borderWidth = Self.edgeThickness
        layer.borderColor = style.edge.cgColor
        layer.shadowOpacity = style.shadow == nil ? 0 : 1
        layer.shadowRadius = style.shadow?.radius ?? 0
        layer.shadowOffset = CGSize(width: 0, height: style.shadow?.y ?? 0)
        layer.shadowColor = style.shadow?.colour.cgColor
    }
}
