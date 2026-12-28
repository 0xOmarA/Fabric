package import AppKit
package import FabricPlatform
internal import FabricComponents

/// The transcript's scroller (DECISIONS "Motion" rule 3; the owner's recording of 2026-11-24, a scroller flashing at every
/// conversation switch): drawn only while the person scrolls the transcript or the pointer is in its pane, as
/// Slack's; a scroll the app makes itself (a conversation's opening place, the list following new messages) never shows
/// it. It stays in its place, in the Accessibility tree and under the pointer (VoiceOver and the window checks press its
/// page areas); only its drawing waits for the person: its opacity is held at zero and its knob and slot are not drawn.
package final class TimelineScroller: NSScroller {
    /// Whether the person is scrolling or the pointer is in the pane, which the transcript sets.
    package var showsForPerson = false {
        didSet {
            guard showsForPerson != oldValue else {
                return
            }
            super.alphaValue = showsForPerson ? 1 : 0
            thumb.visibilityChanged(on: self, fadeOut: !showsForPerson)
            placeThumb()
        }
    }
    /// Slack's thumb.
    private let thumb = ScrollerThumb()

    /// AppKit's own overlay fading is ignored: the person's scrolling and the pointer decide.
    override package var alphaValue: CGFloat {
        get {
            super.alphaValue
        }
        set {
            super.alphaValue = showsForPerson ? 1 : 0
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

    /// Slack's thumb over the knob, only for the person.
    private func placeThumb() {
        thumb.place(on: self, overflows: isEnabled && knobProportion > 0 && knobProportion < 1, ink: FabricColor.color(.scrollerThumb))
    }

    /// AppKit's knob is not drawn: the thumb layer is Slack's.
    override package func drawKnob() {}

    /// No slot: Slack's track is clear.
    override package func drawKnobSlot(in slotRect: NSRect, highlight flag: Bool) {
        // Slack's track is clear.
    }

    /// Overlay scrollers stay available: AppKit gives a subclass that draws its own knob or slot the legacy scroller,
    /// which takes its width from the rows, unless the subclass says it fits over them (it only skips drawing).
    override package class var isCompatibleWithOverlayScrollers: Bool {
        true
    }

    /// A scroller that draws nothing until the person scrolls.
    override package init(frame: NSRect) {
        super.init(frame: frame)
        super.alphaValue = 0
    }

    /// Built in code only.
    package required init?(coder: NSCoder) {
        nil
    }
}

/// What the in-app driver reads of the transcript's scroller (`SuiteRows`): whether it is drawn, so a real-window row can
/// tell that a conversation switch shows no scroller.
extension TimelineScroller: SuiteDrawnRow {
    /// A scroller draws no message body.
    package var suiteBodyView: NSView? {
        nil
    }

    /// The scroller as drawn now: whether it may show and its opacity.
    package var suiteRowState: SuiteRowState? {
        let frame = convert(bounds, to: nil)
        let shown = showsForPerson && !isHidden && super.alphaValue > 0
        return SuiteRowState(
            view: "\(ObjectIdentifier(self))", configurations: 0, label: "", kind: "scroller", textDrawn: false,
            parts: [SuiteDrawnPart(name: shown ? "scroller shown" : "scroller not drawn", frame: frame)])
    }
}

/// The transcript's scroll view: tells the transcript when the person scrolls (wheel or trackpad, not the app) and when
/// the pointer enters or leaves the pane.
package final class TimelineScrollView: NSScrollView {
    /// Signed point delta, or zero for a wheel that reports lines.
    package var personScrolled: (CGFloat) -> Void = { _ in }
    /// The pointer entered (true) or left (false) the pane.
    package var pointerOnStrip: (Bool) -> Void = { _ in }
    private var stripArea: NSTrackingArea?
    /// How far below the pane's top the scroller's track starts, as Slack's.
    package static let trackTop: CGFloat = 48

    /// The scroller floats over the rows whatever the system setting, so rows and their hover fill reach the trailing
    /// edge as Slack's, which lays its scrollbar over them.
    override package var scrollerStyle: NSScroller.Style {
        get { .overlay }
        set { super.scrollerStyle = .overlay }
    }

    /// A wheel or trackpad scroll is the person's.
    override package func scrollWheel(with event: NSEvent) {
        personScrolled(event.hasPreciseScrollingDeltas ? event.scrollingDeltaY : 0)
        super.scrollWheel(with: event)
    }

    /// Follows the pointer over the whole pane.
    override package func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let stripArea {
            removeTrackingArea(stripArea)
        }
        // Slack shows the thumb while the pointer is anywhere in the pane.
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways], owner: self)
        addTrackingArea(area)
        stripArea = area
    }

    /// Whether the event is the strip's own enter or exit: AppKit raises when a tracking area is asked of any other kind
    /// of event, and the pointer's other paths (the transcript's hover, tests moving a pointer) pass moved events here.
    private func isStripEvent(_ event: NSEvent) -> Bool {
        guard event.type == .mouseEntered || event.type == .mouseExited else { return false }
        return event.trackingArea === stripArea
    }

    /// The pointer entered the strip.
    override package func mouseEntered(with event: NSEvent) {
        if isStripEvent(event) {
            pointerOnStrip(true)
        }
        super.mouseEntered(with: event)
    }

    /// The pointer left the strip.
    override package func mouseExited(with event: NSEvent) {
        if isStripEvent(event) {
            pointerOnStrip(false)
        }
        super.mouseExited(with: event)
    }
}
