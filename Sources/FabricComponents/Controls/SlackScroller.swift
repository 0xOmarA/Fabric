package import AppKit

/// Slack's overlay scroll bar: a narrow rounded thumb in from the trailing edge, shown while the pointer is in its pane.
package final class SlackScroller: NSScroller {
    /// The thumb ink every new scroller takes; the app sets it once to a colour that follows the appearance.
    package static var defaultKnobInk: NSColor = .tertiaryLabelColor

    /// The inks of the tracked style: the track, the line down its leading side, and the thumb on it.
    package struct TrackInks {
        /// The track.
        package let track: NSColor
        /// The line down the track's leading side.
        package let edge: NSColor
        /// The thumb.
        package let thumb: NSColor
        /// The line down the track's trailing side, where it has one.
        package let end: NSColor

        /// Inks for the tracked style.
        package init(track: NSColor, edge: NSColor, thumb: NSColor, end: NSColor) {
            self.track = track
            self.edge = edge
            self.thumb = thumb
            self.end = end
        }
    }

    /// The tracked style's inks; the app sets them once to colours that follow the appearance.
    package static var trackInks = TrackInks(track: .controlBackgroundColor, edge: .separatorColor, thumb: .tertiaryLabelColor, end: .separatorColor)

    /// Whether the bar is Slack's always-shown track with its thumb, as Preferences' pane has, in place of the overlay.
    package var tracked = false {
        didSet {
            guard oldValue != tracked else { return }
            super.alphaValue = shows ? 1 : 0
            thumb.visibilityChanged(on: self, fadeOut: false)
            needsDisplay = true
            placeThumb()
        }
    }

    /// Whether the tracked style draws a line in the room it leaves at the trailing side, as Slack's message box does.
    package var drawsTrackEnd = false {
        didSet { placeThumb() }
    }

    /// The thumb's ink.
    package var knobInk: NSColor = SlackScroller.defaultKnobInk {
        didSet { placeThumb() }
    }
    /// The thumb.
    private let thumb = ScrollerThumb()
    /// The tracked style's track, under the thumb.
    private let track = CALayer()
    /// The line down the track's leading side.
    private let trackEdge = CALayer()
    /// The line in the room left at the track's trailing side.
    private let trackEnd = CALayer()

    /// The thumb's width across the bar.
    package static let thumbWidth: CGFloat = 8
    /// The thumb's distance from the trailing edge.
    package static let thumbInset: CGFloat = 4
    /// How long the thumb stays after the pointer leaves the pane.
    package static let hideDelay: TimeInterval = 0.16
    /// The tracked style's track, its leading line included.
    package static let trackWidth: CGFloat = 14
    /// The tracked style's thumb's distance from the track's trailing end.
    package static let trackedThumbInset: CGFloat = 2
    /// The part of the bar the pane's edge covers at the trailing side, which the tracked style leaves clear.
    package static let trackedEdge: CGFloat = 1

    /// Whether the bar shows now: always when tracked, else while the pointer is in the pane.
    private var shows: Bool {
        tracked || pointerInPane
    }

    /// Whether the pointer is in the pane, which shows the thumb.
    package private(set) var pointerInPane = false {
        didSet {
            guard oldValue != pointerInPane, !tracked else { return }
            super.alphaValue = shows ? 1 : 0
            thumb.visibilityChanged(on: self, fadeOut: !shows)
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
        set { super.alphaValue = shows ? 1 : 0 }
    }

    /// Tracks the pointer over the scroll view it now sits in.
    override package func viewDidMoveToSuperview() {
        super.viewDidMoveToSuperview()
        if let paneArea, let trackedPane { trackedPane.removeTrackingArea(paneArea) }
        paneArea = nil
        trackedPane = unsafe superview
        trackPane()
    }

    /// A pane out of a window has no visible part: the area follows it into one, and the inks take the window's look
    /// before its first frame rather than after it.
    override package func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        trackPane()
        placeThumb()
    }

    /// A new size can follow a new pane size: the area follows.
    override package func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        trackPane()
    }

    /// A new place can follow a new pane width: the area follows.
    override package func setFrameOrigin(_ newOrigin: NSPoint) {
        super.setFrameOrigin(newOrigin)
        trackPane()
    }

    /// Fits the pane's area to the pane's own visible bounds, as a scroll view's visible rect reaches past them.
    private func trackPane() {
        guard let pane = trackedPane else { return }
        let rect = pane.visibleRect.intersection(pane.bounds)
        if let paneArea {
            guard paneArea.rect != rect else { return }
            pane.removeTrackingArea(paneArea)
        }
        let area = NSTrackingArea(rect: rect, options: [.mouseEnteredAndExited, .activeAlways], owner: self, userInfo: nil)
        pane.addTrackingArea(area)
        paneArea = area
    }

    /// The pointer entered the pane: the thumb shows.
    override package func mouseEntered(with event: NSEvent) {
        guard [.mouseEntered, .mouseExited].contains(event.type), event.trackingArea === paneArea else { return super.mouseEntered(with: event) }
        leaving += 1
        pointerInPane = true
    }

    /// The pointer left the pane: the thumb goes after a moment.
    override package func mouseExited(with event: NSEvent) {
        guard [.mouseEntered, .mouseExited].contains(event.type), event.trackingArea === paneArea else { return super.mouseExited(with: event) }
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

    /// Whether the content runs past the pane, which alone gives the thumb a place.
    package var overflows: Bool {
        isEnabled && knobProportion > 0 && knobProportion < 1
    }

    /// The scroll view enabled or disabled the bar as its content outgrew the pane or fit it: the thumb follows.
    override package var isEnabled: Bool {
        didSet { placeThumb() }
    }

    /// Puts the thumb where the knob is, only while the bar shows and the content overflows, whatever alpha AppKit's
    /// overlay animation gives the bar.
    private func placeThumb() {
        placeTrack()
        thumb.place(on: self, overflows: overflows, ink: tracked ? Self.trackInks.thumb : knobInk)
    }

    /// Lays the tracked style's track and its leading line under the thumb; hidden otherwise.
    private func placeTrack() {
        wantsLayer = true
        guard let host = layer else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        if track.superlayer !== host { host.addSublayer(track) }
        if trackEdge.superlayer !== track { track.addSublayer(trackEdge) }
        if trackEnd.superlayer !== host { host.addSublayer(trackEnd) }
        track.isHidden = !tracked
        trackEnd.isHidden = !(tracked && drawsTrackEnd)
        let rect = Self.trackRect(of: self)
        track.frame = rect
        let leftToRight = userInterfaceLayoutDirection != .rightToLeft
        trackEdge.frame = CGRect(x: leftToRight ? 0 : rect.width - 1, y: 0, width: 1, height: rect.height)
        trackEnd.frame = CGRect(x: leftToRight ? rect.maxX : rect.minX - Self.trackedEdge, y: rect.minY, width: Self.trackedEdge, height: rect.height)
        effectiveAppearance.performAsCurrentDrawingAppearance {
            self.track.backgroundColor = Self.trackInks.track.cgColor
            self.trackEdge.backgroundColor = Self.trackInks.edge.cgColor
            self.trackEnd.backgroundColor = Self.trackInks.end.cgColor
        }
    }

    /// AppKit's knob is not drawn: the thumb layer is Slack's.
    override package func drawKnob() {}

    /// Slack's track is clear.
    override package func drawKnobSlot(in slotRect: NSRect, highlight flag: Bool) {}

    /// The tracked style's track: at the trailing side, clear of the pane's edge.
    static func trackRect(of scroller: NSScroller) -> NSRect {
        let bounds = scroller.bounds
        let x = scroller.userInterfaceLayoutDirection == .rightToLeft ? bounds.minX + trackedEdge : bounds.maxX - trackedEdge - trackWidth
        return NSRect(x: x, y: bounds.minY, width: trackWidth, height: bounds.height)
    }

    /// Gives `scroll` Slack's overlay scroller in place of its own, whatever the Mac's scroll bar setting.
    package static func install(in scroll: NSScrollView?, tracked: Bool = false) {
        guard let scroll, !(scroll.verticalScroller is SlackScroller) else { return }
        scroll.hasVerticalScroller = true
        let scroller = SlackScroller(frame: .zero)
        scroller.tracked = tracked
        scroll.verticalScroller = scroller
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
    }

    /// A bar that takes room beside its pane is as wide as the tracked style's track and the edge beyond it.
    override package class func scrollerWidth(for controlSize: NSControl.ControlSize, scrollerStyle: NSScroller.Style) -> CGFloat {
        scrollerStyle == .legacy ? trackWidth + trackedEdge : super.scrollerWidth(for: controlSize, scrollerStyle: scrollerStyle)
    }

    /// Stays an overlay scroller although it draws its own parts.
    override package class var isCompatibleWithOverlayScrollers: Bool {
        true
    }

    /// The strip across the bar the thumb takes, at the trailing edge (the leading one right to left).
    package static func lane(of scroller: NSScroller, in rect: NSRect) -> NSRect {
        let bounds = scroller.bounds
        if (scroller as? SlackScroller)?.tracked == true {
            let track = trackRect(of: scroller)
            let x = scroller.userInterfaceLayoutDirection == .rightToLeft ? track.minX + trackedThumbInset : track.maxX - trackedThumbInset - thumbWidth
            return NSRect(x: x, y: rect.minY, width: thumbWidth, height: rect.height)
        }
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
    /// Only an exit animates. A returning pointer must see the current position on the first frame.
    static let exitKey = "fabric.scroller.exit"

    /// A thumb on no scroller yet.
    package init() {}

    /// The view's alpha is already at its final value. Fade just its presentation after the pane's
    /// hold interval, so an exit needs no completion handler and cannot hide a subsequent entrance.
    package func visibilityChanged(on scroller: NSScroller, fadeOut: Bool, reduced: Bool = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion) {
        guard let host = scroller.layer else { return }
        host.removeAnimation(forKey: Self.exitKey)
        guard fadeOut, !reduced, !layer.isHidden, layer.superlayer === host, !scroller.isHiddenOrHasHiddenAncestor else { return }
        let fade = CABasicAnimation(keyPath: #keyPath(CALayer.opacity))
        fade.fromValue = 1
        fade.toValue = 0
        fade.duration = 0.1
        fade.timingFunction = CAMediaTimingFunction(controlPoints: 0.25, 0.1, 0.25, 1)
        ReachableHover.holdFirstFrame(fade)
        host.add(fade, forKey: Self.exitKey)
    }

    /// The scroller controls opacity. A document that fits has no thumb even in a tracked pane.
    package func place(on scroller: NSScroller, overflows: Bool, ink: NSColor) {
        scroller.wantsLayer = true
        guard let host = scroller.layer else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        if layer.superlayer !== host { host.addSublayer(layer) }
        layer.zPosition = 1
        let rect = SlackScroller.lane(of: scroller, in: scroller.rect(for: .knob))
        if layer.frame != rect, scroller.alphaValue == 0 {
            // Never show a new conversation's position through the previous one's fading thumb.
            host.removeAnimation(forKey: Self.exitKey)
        }
        layer.isHidden = !overflows || rect.width <= 0 || rect.height <= 0
        layer.frame = rect
        layer.cornerRadius = SlackScroller.thumbWidth / 2
        scroller.effectiveAppearance.performAsCurrentDrawingAppearance { self.layer.backgroundColor = ink.cgColor }
    }
}
