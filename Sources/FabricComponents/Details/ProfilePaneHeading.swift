public import AppKit

/// The profile title row, as Slack's flexpane header heads its profile pane.
nonisolated package enum ProfilePaneHeadingMetrics {
    /// Height of the title row.
    package static let titleHeight: CGFloat = 49
    /// The title inset for the first page.
    package static let inset: CGFloat = 16
    /// The trailing inset of Close.
    package static let trailing: CGFloat = 12
    /// The Back control's inset on pushed pages.
    package static let backInset: CGFloat = 12
    /// The title's starting edge beside Back.
    package static let pushedTitleLeading: CGFloat = 40
    /// The reserved title clearance before the end of the pane.
    package static let titleClearance: CGFloat = 56
    /// Close and Back share the standard details target.
    package static let controlSide = ConversationDetailsHeaderMetrics.controlSide
}

/// The profile title and native navigation controls.
open class ProfilePaneHeading: NSView {
    /// The heading accessible in either mode.
    private let heading: NSTextField
    /// The native navigation controls.
    private let back: NSButton
    /// The Close target.
    private let close: NSButton

    /// Installs the title and available navigation actions.
    package init(heading: NSTextField, back: NSButton, close: NSButton) {
        self.heading = heading
        self.back = back
        self.close = close
        super.init(frame: .zero)
        wantsLayer = true
        addSubview(back)
        addSubview(heading)
        addSubview(close)
    }

    /// The pane assembles its own navigation controls in code.
    public required init?(coder: NSCoder) { nil }

    /// Positions the navigation and title from the top.
    override public var isFlipped: Bool { true }

    /// Shows only the navigation available in the current pane.
    package func showTitle(_ title: String, canGoBack: Bool) {
        heading.stringValue = title
        back.isHidden = !canGoBack
        needsLayout = true
    }

    /// The title row's height.
    package var height: CGFloat {
        ProfilePaneHeadingMetrics.titleHeight
    }

    /// Gives the title all the clear space before Close.
    override open func layout() {
        super.layout()
        let side = ProfilePaneHeadingMetrics.controlSide
        let centre = ProfilePaneHeadingMetrics.titleHeight / 2
        let leading = back.isHidden ? ProfilePaneHeadingMetrics.inset : ProfilePaneHeadingMetrics.pushedTitleLeading
        let y = centre - side / 2
        back.frame = CGRect(x: ProfilePaneHeadingMetrics.backInset, y: y, width: side, height: side)
        heading.sizeToFit()
        let titleHeight = heading.frame.height
        let width = max(bounds.width - leading - ProfilePaneHeadingMetrics.titleClearance, 0)
        heading.frame = CGRect(x: leading - ProfileDocumentMetrics.fieldInset, y: centre - titleHeight / 2, width: min(width, heading.frame.width), height: titleHeight)
        close.frame = CGRect(x: bounds.width - ProfilePaneHeadingMetrics.trailing - side, y: y, width: side, height: side)
    }
}
