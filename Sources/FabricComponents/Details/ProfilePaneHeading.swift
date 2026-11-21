public import AppKit

/// The 44 pt profile title row (DESIGN §3.13.3 and people/027).
nonisolated package enum ProfilePaneHeadingMetrics {
    /// Full title row, with no rule under it.
    package static let height: CGFloat = 44
    /// The title inset for the first page.
    package static let inset: CGFloat = 14
    /// The trailing inset of the glass Close control.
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

/// The profile title, optional Back and the native glass Close control.
open class ProfilePaneHeading: NSView {
    /// The heading accessible in either mode.
    private let heading: NSTextField
    /// The native navigation controls.
    private let back: NSButton
    /// The Close target.
    private let close: NSButton
    /// The platform's glass circle around Close.
    private let glass = NSGlassEffectView()

    /// Installs the title and available navigation actions.
    package init(heading: NSTextField, back: NSButton, close: NSButton) {
        self.heading = heading
        self.back = back
        self.close = close
        super.init(frame: .zero)
        wantsLayer = true
        let glassContent = NSView()
        glassContent.addSubview(close)
        glass.contentView = glassContent
        glass.cornerRadius = ProfilePaneHeadingMetrics.controlSide / 2
        addSubview(back)
        addSubview(heading)
        addSubview(glass)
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

    /// Gives the title all the clear space before the trailing Glass control.
    override open func layout() {
        super.layout()
        let side = ProfilePaneHeadingMetrics.controlSide
        let centre = ProfilePaneHeadingMetrics.height / 2
        let leading = back.isHidden ? ProfilePaneHeadingMetrics.inset : ProfilePaneHeadingMetrics.pushedTitleLeading
        let y = centre - side / 2
        back.frame = CGRect(x: ProfilePaneHeadingMetrics.backInset, y: y, width: side, height: side)
        heading.sizeToFit()
        let height = heading.frame.height
        let width = max(bounds.width - leading - ProfilePaneHeadingMetrics.titleClearance, 0)
        heading.frame = CGRect(x: leading, y: centre - height / 2, width: width, height: height)
        glass.frame = CGRect(x: bounds.width - ProfilePaneHeadingMetrics.trailing - side, y: y, width: side, height: side)
        close.frame = CGRect(x: 0, y: 0, width: side, height: side)
    }
}
