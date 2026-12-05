public import AppKit

/// The thread panel's title row in DESIGN C54: the title at the leading inset and ⋮ and close at the trailing edge.
package struct ThreadPanelHeaderMetrics {
    /// Height available for the title and controls.
    package let titleRow: CGFloat
    /// Space from the leading edge to the title.
    package let leading: CGFloat
    /// Space from Close to the trailing edge.
    package let trailing: CGFloat
    /// The square action target.
    package let buttonSide: CGFloat
    /// The gap between the trailing actions.
    package let buttonGap: CGFloat
    /// At least this much space remains between the title and the action group.
    package static let titleClearance: CGFloat = 8

    /// The title row's alignments and the actions' size and spacing.
    package init(titleRow: CGFloat, leading: CGFloat, trailing: CGFloat, buttonSide: CGFloat, buttonGap: CGFloat) {
        self.titleRow = titleRow
        self.leading = leading
        self.trailing = trailing
        self.buttonSide = buttonSide
        self.buttonGap = buttonGap
    }
}

/// The thread panel's title and its trailing native controls.
open class ThreadPanelHeader: NSView {
    /// The title row's alignments.
    private let metrics: ThreadPanelHeaderMetrics
    /// The title's measured native label.
    private let heading: NSTextField
    /// The thread menu button.
    private let moreControl: NSButton
    /// Close the thread panel.
    private let closeControl: NSButton

    /// Installs the controls in reading order. The caller binds labels, available actions and native targets.
    package init(metrics: ThreadPanelHeaderMetrics, heading: NSTextField, more: NSButton, close: NSButton) {
        self.metrics = metrics
        self.heading = heading
        moreControl = more
        closeControl = close
        super.init(frame: .zero)
        wantsLayer = true
        for view in [heading, more, close] as [NSView] {
            addSubview(view)
        }
    }

    /// Headers are composed in code.
    public required init?(coder: NSCoder) { nil }

    /// Aligns the title and the controls in top-leading coordinates.
    override public var isFlipped: Bool { true }

    /// Centres the title and the controls in the title row. A panel too narrow for the title beside the controls gives
    /// the title the row's top and the controls its foot.
    package func layoutHeader() {
        let side = metrics.buttonSide
        let top = ((metrics.titleRow - side) / 2).rounded()
        closeControl.frame = CGRect(x: bounds.width - metrics.trailing - side, y: top, width: side, height: side)
        moreControl.frame = CGRect(x: closeControl.frame.minX - metrics.buttonGap - side, y: top, width: side, height: side)
        let end = (moreControl.isHidden ? closeControl : moreControl).frame.minX - ThreadPanelHeaderMetrics.titleClearance
        let titleSize = heading.fittingSize
        if end - metrics.leading < titleSize.width {
            heading.frame = CGRect(
                x: metrics.leading, y: 0, width: max(0, bounds.width - metrics.leading - metrics.trailing), height: titleSize.height)
            heading.isHidden = heading.frame.width < titleSize.width
            let controlsY = max(0, metrics.titleRow - side)
            closeControl.frame.origin.y = controlsY
            moreControl.frame.origin.y = controlsY
            return
        }
        heading.isHidden = false
        heading.frame = CGRect(
            x: metrics.leading, y: ((metrics.titleRow - titleSize.height) / 2).rounded(), width: titleSize.width, height: titleSize.height)
    }
}
