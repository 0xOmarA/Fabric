package import AppKit
package import FabricPlatform

/// The transcript's scroller (DECISIONS "Motion" rule 3; the owner's recording of 2026-11-24, a scroller flashing at every
/// conversation switch): drawn only while the person scrolls the transcript or rests the pointer on its strip, as
/// Slack's; a scroll the app makes itself (a conversation's opening place, the list following new messages) never shows
/// it. It stays in its place, in the Accessibility tree and under the pointer (VoiceOver and the window checks press its
/// page areas); only its drawing waits for the person: its opacity is held at zero and its knob and slot are not drawn.
package final class TimelineScroller: NSScroller {
    /// Whether the person is scrolling or resting the pointer on the strip, which the transcript sets.
    package var showsForPerson = false {
        didSet {
            guard showsForPerson != oldValue else {
                return
            }
            super.alphaValue = showsForPerson ? wantedAlpha : 0
            needsDisplay = true
        }
    }

    /// The opacity AppKit gives the scroller, applied while the person scrolls.
    private var wantedAlpha: CGFloat = 1

    /// AppKit's opacity, held at zero while the person is not scrolling.
    override package var alphaValue: CGFloat {
        get {
            super.alphaValue
        }
        set {
            wantedAlpha = newValue
            super.alphaValue = showsForPerson ? newValue : 0
        }
    }

    /// The knob, only for the person.
    override package func drawKnob() {
        guard showsForPerson else {
            return
        }
        super.drawKnob()
    }

    /// The slot, only for the person.
    override package func drawKnobSlot(in slotRect: NSRect, highlight flag: Bool) {
        guard showsForPerson else {
            return
        }
        super.drawKnobSlot(in: slotRect, highlight: flag)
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
/// the pointer enters or leaves the scroller's strip along the trailing edge.
package final class TimelineScrollView: NSScrollView {
    /// The person scrolled.
    package var personScrolled: () -> Void = {}
    /// The pointer entered (true) or left (false) the scroller's strip.
    package var pointerOnStrip: (Bool) -> Void = { _ in }
    /// The strip's tracking area.
    private var stripArea: NSTrackingArea?
    /// The strip's width along the trailing edge: the width AppKit gives a scroller that takes its own room, which an
    /// overlay scroller grows to under the pointer.
    private static var stripWidth: CGFloat {
        NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy)
    }

    /// The scroller floats over the rows whatever the system setting, so rows and their hover fill reach the trailing
    /// edge as Slack's, which lays its scrollbar over them.
    override package var scrollerStyle: NSScroller.Style {
        get { .overlay }
        set { super.scrollerStyle = .overlay }
    }

    /// A wheel or trackpad scroll is the person's.
    override package func scrollWheel(with event: NSEvent) {
        personScrolled()
        super.scrollWheel(with: event)
    }

    /// Follows the strip along the trailing edge.
    override package func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let stripArea {
            removeTrackingArea(stripArea)
        }
        let leading = userInterfaceLayoutDirection == .rightToLeft
        let strip = NSRect(x: leading ? bounds.minX : bounds.maxX - Self.stripWidth, y: bounds.minY, width: Self.stripWidth, height: bounds.height)
        let area = NSTrackingArea(rect: strip, options: [.mouseEnteredAndExited, .activeInKeyWindow], owner: self)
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
