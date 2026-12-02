public import AppKit

/// The thread panel title row in DESIGN C54, aligned to the adjoining conversation header.
package struct ThreadPanelHeaderMetrics {
    /// Height available for the title, room and controls.
    package let titleRow: CGFloat
    /// Space from the leading edge to the title.
    package let leading: CGFloat
    /// Space from Close to the trailing edge.
    package let trailing: CGFloat
    /// The square action target.
    package let buttonSide: CGFloat
    /// The gap between the trailing actions.
    package static let buttonGap: CGFloat = 8
    /// From the title's visible ink to the room's.
    package static let titleGap: CGFloat = 11
    /// At least this much space remains between the room's box and the action group.
    package static let roomClearance: CGFloat = 8
    /// Enough room to convey meaningful text in the room link.
    package static let minimumRoomWidth: CGFloat = 24
    /// The private room's inline membership mark.
    package static let markSize = CGSize(width: 14, height: 11)
    /// From the mark to the room name.
    package static let markGap: CGFloat = 4
    /// AppKit's leading text inset in the non-editable title field.
    package static let titleCellInset: CGFloat = 2

    /// The thread reuses the adjoining conversation header's three shared alignments and action size.
    package init(titleRow: CGFloat, leading: CGFloat, trailing: CGFloat, buttonSide: CGFloat) {
        self.titleRow = titleRow
        self.leading = leading
        self.trailing = trailing
        self.buttonSide = buttonSide
    }
}

/// The thread panel's title, link to the original message and trailing native controls.
open class ThreadPanelHeader: NSView {
    /// The shared conversation header alignment.
    private let metrics: ThreadPanelHeaderMetrics
    /// The title's measured native label.
    private let heading: NSTextField
    /// The room name link.
    private let roomLink: NSButton
    /// The private room's decoration.
    private let roomMark: NSImageView
    /// The thread menu button.
    private let moreControl: NSButton
    /// Close the thread panel.
    private let closeControl: NSButton

    /// Installs the controls in reading order. The caller binds labels, available actions and native targets.
    package init(
        metrics: ThreadPanelHeaderMetrics, heading: NSTextField, room: NSButton, mark: NSImageView, more: NSButton, close: NSButton
    ) {
        self.metrics = metrics
        self.heading = heading
        roomLink = room
        roomMark = mark
        moreControl = more
        closeControl = close
        super.init(frame: .zero)
        wantsLayer = true
        for view in [heading, mark, room, more, close] as [NSView] {
            addSubview(view)
        }
    }

    /// Headers are composed in code.
    public required init?(coder: NSCoder) { nil }

    /// Aligns the title and room link in top-leading coordinates.
    override public var isFlipped: Bool { true }

    /// Places the room's ink on the title baseline before the menu and Close.
    package func layoutHeader(titleInkEnd: CGFloat, roomInkStart: CGFloat, showsMark: Bool) {
        let side = metrics.buttonSide
        let top = ((metrics.titleRow - side) / 2).rounded()
        closeControl.frame = CGRect(x: bounds.width - metrics.trailing - side, y: top, width: side, height: side)
        moreControl.frame = CGRect(x: closeControl.frame.minX - ThreadPanelHeaderMetrics.buttonGap - side, y: top, width: side, height: side)
        let end = (moreControl.isHidden ? closeControl : moreControl).frame.minX - ThreadPanelHeaderMetrics.roomClearance
        let titleSize = heading.fittingSize
        if end - metrics.leading < titleSize.width {
            heading.frame = CGRect(x: metrics.leading, y: 0,
                                   width: max(0, bounds.width - metrics.leading - metrics.trailing), height: titleSize.height)
            heading.isHidden = heading.frame.width < titleSize.width
            let controlsY = max(0, metrics.titleRow - side)
            closeControl.frame.origin.y = controlsY
            moreControl.frame.origin.y = controlsY
            roomLink.isHidden = true
            roomMark.isHidden = true
            return
        }
        heading.isHidden = false
        heading.frame = CGRect(
            x: metrics.leading, y: ((metrics.titleRow - titleSize.height) / 2).rounded(),
            width: min(titleSize.width, max(end - metrics.leading, 0)), height: titleSize.height)

        var roomX = heading.frame.minX + ThreadPanelHeaderMetrics.titleCellInset + titleInkEnd + ThreadPanelHeaderMetrics.titleGap
        let baseline = heading.frame.minY + heading.firstBaselineOffsetFromTop
        if showsMark {
            let size = ThreadPanelHeaderMetrics.markSize
            roomMark.frame = CGRect(x: roomX, y: baseline - size.height, width: size.width, height: size.height)
            roomX = roomMark.frame.maxX + ThreadPanelHeaderMetrics.markGap
        }
        let roomSize = roomLink.intrinsicContentSize
        let leading = roomX - roomInkStart
        let available = end - leading
        roomLink.isHidden = roomLink.title.isEmpty || available < ThreadPanelHeaderMetrics.minimumRoomWidth
        roomMark.isHidden = !showsMark || roomLink.isHidden
        roomLink.frame = CGRect(x: leading, y: 0, width: max(min(roomSize.width, available), 0), height: roomSize.height)
        roomLink.frame.origin.y = (baseline - roomLink.firstBaselineOffsetFromTop).rounded()
    }
}
