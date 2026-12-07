import AppKit
internal import FabricComponents

/// Slack's scroll track beside an editor whose text runs past its limit: always shown then, across the editor's padded
/// height at the box's inner trailing edge, its thumb following the text and the text following the thumb.
@MainActor
final class ComposerTextTrack: NSObject {
    /// The room the track takes from the text column.
    static let width = SlackScroller.trackWidth + SlackScroller.trackedEdge
    /// The editor's padding above and below its text, which the track spans and Slack's scroll counts.
    static let padding = ComposerLayout.editorPadding / 2

    /// The track and its thumb.
    let scroller = SlackScroller(frame: .zero)
    /// The editor's scroll view.
    private weak var scroll: NSScrollView?

    /// A hidden track that follows `scroll`.
    init(following scroll: NSScrollView) {
        self.scroll = scroll
        super.init()
        scroller.tracked = true
        scroller.drawsTrackEnd = true
        scroller.isHidden = true
        scroller.target = self
        scroller.action = #selector(dragged(_:))
        scroll.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(clipMoved(_:)), name: NSView.boundsDidChangeNotification, object: scroll.contentView)
    }

    /// The line bottoms of text in a field `width` wide, measured by `lines`, and whether the track shows beside it: once
    /// the text runs past Slack's limit for a window `windowHeight` tall, it lays out narrower by the track. While the
    /// track shows (`shown`) the text is measured at that width first, so typing never lays it out at two widths.
    static func fit(width: CGFloat, windowHeight: CGFloat?, shown: inout Bool, lines: (CGFloat) -> [CGFloat]) -> (bottoms: [CGFloat], tracked: Bool) {
        guard let windowHeight else {
            shown = false
            return (lines(width), false)
        }
        let room = ComposerLayout.textRoom(windowHeight: windowHeight)
        if shown {
            let narrow = lines(width - Self.width)
            if (narrow.last ?? 0) > room { return (narrow, true) }
        }
        let full = lines(width)
        shown = (full.last ?? 0) > room
        return shown ? (lines(width - Self.width), true) : (full, false)
    }

    /// Shows the track at `frame` in the scroll view's superview, or hides it with none.
    func place(_ frame: CGRect?) {
        guard let scroll, let host = unsafe scroll.superview else { return }
        if unsafe scroller.superview !== host { host.addSubview(scroller, positioned: .above, relativeTo: scroll) }
        scroller.isHidden = frame == nil
        if let frame, scroller.frame != frame { scroller.frame = frame }
        follow()
    }

    /// The text scrolled: the thumb follows.
    @objc private func clipMoved(_ note: Notification) {
        follow()
    }

    /// Sets the thumb's length and place from the text's scroll, the padding counted as Slack's editor counts it.
    private func follow() {
        guard !scroller.isHidden, let scroll, let document = scroll.documentView else { return }
        let visible = scroll.contentView.bounds
        let range = document.frame.height - visible.height
        scroller.isEnabled = range > 0.5
        scroller.knobProportion = (visible.height + 2 * Self.padding) / (document.frame.height + 2 * Self.padding)
        scroller.doubleValue = range > 0 ? min(max(visible.minY / range, 0), 1) : 0
    }

    /// The thumb was dragged or the track clicked: the text scrolls to match.
    @objc private func dragged(_ sender: NSScroller) {
        guard let scroll, let document = scroll.documentView else { return }
        let clip = scroll.contentView
        let range = max(document.frame.height - clip.bounds.height, 0)
        var y = clip.bounds.minY
        switch sender.hitPart {
        case .decrementPage: y -= clip.bounds.height
        case .incrementPage: y += clip.bounds.height
        default: y = sender.doubleValue * range
        }
        clip.scroll(to: NSPoint(x: clip.bounds.minX, y: min(max(y, 0), range)))
        scroll.reflectScrolledClipView(clip)
    }
}
