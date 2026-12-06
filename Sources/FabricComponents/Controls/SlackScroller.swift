package import AppKit

/// Slack's overlay scroll bar: a narrow rounded thumb in from the trailing edge, shown while the pointer is in its pane.
package final class SlackScroller: NSScroller {
    /// The thumb ink every new scroller takes; the app sets it once to a colour that follows the appearance.
    package static var defaultKnobInk: NSColor = .tertiaryLabelColor

    /// The thumb's ink.
    package var knobInk: NSColor = SlackScroller.defaultKnobInk {
        didSet { placeThumb() }
    }
    /// The thumb.
    private let thumb = ScrollerThumb()

    /// The thumb's width across the bar.
    package static let thumbWidth: CGFloat = 8
    /// The thumb's distance from the trailing edge.
    package static let thumbInset: CGFloat = 4
    /// How long the thumb stays after the pointer leaves the pane.
    package static let hideDelay: TimeInterval = 0.16

    /// Whether the pointer is in the pane, which shows the thumb.
    package private(set) var pointerInPane = false {
        didSet {
            super.alphaValue = pointerInPane ? 1 : 0
            placeThumb()
        }
    }
    /// The pane's tracking area, on the scroll view.
    private var paneArea: NSTrackingArea?
    /// The view that carries it.
    private weak var trackedPane: NSView?
    /// Counts leavings, so a late hide never follows a return.
    private var leaving = 0

    /// A scroller hidden until the pointer enters its pane.
    override package init(frame: NSRect) {
        super.init(frame: frame)
        super.alphaValue = 0
    }

    /// Built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// AppKit's own overlay fading is ignored: the pane's pointer decides.
    override package var alphaValue: CGFloat {
        get { super.alphaValue }
        set { super.alphaValue = pointerInPane ? 1 : 0 }
    }

    /// Tracks the pointer over the scroll view it now sits in.
    override package func viewDidMoveToSuperview() {
        super.viewDidMoveToSuperview()
        if let paneArea, let trackedPane { trackedPane.removeTrackingArea(paneArea) }
        paneArea = nil
        guard let pane = unsafe superview else { return }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self, userInfo: nil)
        pane.addTrackingArea(area)
        paneArea = area
        trackedPane = pane
    }

    /// The pointer entered the pane: the thumb shows.
    override package func mouseEntered(with event: NSEvent) {
        guard event.trackingArea === paneArea else { return super.mouseEntered(with: event) }
        leaving += 1
        pointerInPane = true
    }

    /// The pointer left the pane: the thumb goes after a moment.
    override package func mouseExited(with event: NSEvent) {
        guard event.trackingArea === paneArea else { return super.mouseExited(with: event) }
        leaving += 1
        let mark = leaving
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.hideDelay) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.leaving == mark else { return }
                self.pointerInPane = false
            }
        }
    }

    /// The knob moved: the thumb follows.
    override package var doubleValue: Double {
        didSet { placeThumb() }
    }

    /// The knob's length changed: the thumb follows.
    override package var knobProportion: CGFloat {
        didSet { placeThumb() }
    }

    /// The bar was laid out: the thumb follows.
    override package func layout() {
        super.layout()
        placeThumb()
    }

    /// The appearance changed: the thumb takes its ink in it.
    override package func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        placeThumb()
    }

    /// Puts the thumb where the knob is.
    private func placeThumb() {
        thumb.place(on: self, shown: true, ink: knobInk)
    }

    /// AppKit's knob is not drawn: the thumb layer is Slack's.
    override package func drawKnob() {}

    /// Slack's track is clear.
    override package func drawKnobSlot(in slotRect: NSRect, highlight flag: Bool) {}

    /// Stays an overlay scroller although it draws its own parts.
    override package class var isCompatibleWithOverlayScrollers: Bool {
        true
    }

    /// The strip across the bar the thumb takes, at the trailing edge (the leading one right to left).
    package static func lane(of scroller: NSScroller, in rect: NSRect) -> NSRect {
        let bounds = scroller.bounds
        if bounds.height >= bounds.width {
            let x = scroller.userInterfaceLayoutDirection == .rightToLeft ? bounds.minX + thumbInset : bounds.maxX - thumbInset - thumbWidth
            return NSRect(x: x, y: rect.minY, width: thumbWidth, height: rect.height)
        }
        return NSRect(x: rect.minX, y: bounds.maxY - thumbInset - thumbWidth, width: rect.width, height: thumbWidth)
    }
}

/// Slack's thumb as a layer over a scroller's knob, since AppKit draws an overlay knob only while its overlay shows.
@MainActor
package final class ScrollerThumb {
    /// The thumb.
    private let layer = CALayer()

    /// A thumb on no scroller yet.
    package init() {}

    /// Puts the thumb over `scroller`'s knob in `ink`, hidden unless `shown` and the knob has a length.
    package func place(on scroller: NSScroller, shown: Bool, ink: NSColor) {
        scroller.wantsLayer = true
        guard let host = scroller.layer else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        if layer.superlayer !== host { host.addSublayer(layer) }
        layer.zPosition = 1
        let rect = SlackScroller.lane(of: scroller, in: scroller.rect(for: .knob))
        layer.isHidden = !shown || rect.width <= 0 || rect.height <= 0
        layer.frame = rect
        layer.cornerRadius = SlackScroller.thumbWidth / 2
        scroller.effectiveAppearance.performAsCurrentDrawingAppearance { self.layer.backgroundColor = ink.cgColor }
    }
}
