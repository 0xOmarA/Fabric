public import AppKit

/// The 44 pt profile title row (DESIGN §3.13.3 and people/027).
nonisolated package enum ProfilePaneHeadingMetrics {
    /// Height of the title row, with or without conversation context.
    package static let titleHeight: CGFloat = 44
    /// Second row for the conversation name and its kind.
    package static let contextHeight: CGFloat = 34
    /// The title inset for the first page.
    package static let inset: CGFloat = 16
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
    /// The context glyph and its space before the link.
    package static let contextGlyph: CGFloat = 12
    /// The space between the kind and the conversation title.
    package static let contextGap: CGFloat = 6
    /// The point beneath the context that aligns with the conversation's rule.
    package static let rule: CGFloat = 1
}

/// The profile title, optional conversation context and native navigation controls.
open class ProfilePaneHeading: NSView {
    /// The heading accessible in either mode.
    private let heading: NSTextField
    /// The native navigation controls.
    private let back: NSButton
    /// The Close target.
    private let close: NSButton
    /// The platform's glass circle around Close.
    private let glass = NSGlassEffectView()
    /// The link when the active conversation has a composer to focus.
    private let contextLink: NSButton
    /// The room name when the composer is unavailable.
    private let contextLabel: NSTextField
    /// The conversation's decorative kind.
    private let contextKind: NSImageView
    /// The rule under the conversation context.
    package let contextRule = NSView()

    /// Installs the title and available navigation actions.
    package init(heading: NSTextField, back: NSButton, close: NSButton, contextLink: NSButton, contextLabel: NSTextField, contextKind: NSImageView) {
        self.heading = heading
        self.back = back
        self.close = close
        self.contextLink = contextLink
        self.contextLabel = contextLabel
        self.contextKind = contextKind
        super.init(frame: .zero)
        wantsLayer = true
        let glassContent = NSView()
        glassContent.addSubview(close)
        glass.contentView = glassContent
        glass.cornerRadius = ProfilePaneHeadingMetrics.controlSide / 2
        addSubview(back)
        addSubview(heading)
        addSubview(glass)
        addSubview(contextKind)
        contextLink.cell?.lineBreakMode = .byTruncatingTail
        contextLabel.lineBreakMode = .byTruncatingTail
        addSubview(contextLink)
        addSubview(contextLabel)
        contextRule.wantsLayer = true
        contextRule.setAccessibilityElement(false)
        addSubview(contextRule)
        showContext(nil, kind: nil, canLink: false)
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

    /// Sets the conversation shown on the optional second row.
    package func showContext(_ title: String?, kind: NSImage?, canLink: Bool) {
        let isPresent = title?.isEmpty == false
        contextLink.title = title ?? ""
        contextLabel.stringValue = title ?? ""
        contextKind.image = kind
        contextKind.isHidden = !isPresent
        contextLink.isHidden = !isPresent || !canLink
        contextLabel.isHidden = !isPresent || canLink
        contextRule.isHidden = !isPresent
        needsLayout = true
    }

    /// Applies the resolved separator colour to the native rule.
    package func setRuleColour(_ colour: NSColor) {
        contextRule.layer?.backgroundColor = colour.cgColor
    }

    /// The measured title and conversation rows, when present.
    package var height: CGFloat {
        ProfilePaneHeadingMetrics.titleHeight + (contextKind.isHidden ? 0 : ProfilePaneHeadingMetrics.contextHeight)
    }

    /// Gives the title all the clear space before the trailing Glass control.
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
        heading.frame = CGRect(x: leading, y: centre - titleHeight / 2, width: width, height: titleHeight)
        glass.frame = CGRect(x: bounds.width - ProfilePaneHeadingMetrics.trailing - side, y: y, width: side, height: side)
        close.frame = CGRect(x: 0, y: 0, width: side, height: side)
        guard !contextKind.isHidden else {
            return
        }
        let contextCentre = ProfilePaneHeadingMetrics.titleHeight + ProfilePaneHeadingMetrics.contextHeight / 2
        let glyphSide = ProfilePaneHeadingMetrics.contextGlyph
        contextKind.frame = CGRect(x: ProfilePaneHeadingMetrics.inset, y: contextCentre - glyphSide / 2, width: glyphSide, height: glyphSide)
        let start = contextKind.frame.maxX + ProfilePaneHeadingMetrics.contextGap
        let available = max(bounds.width - start - ProfilePaneHeadingMetrics.inset, 0)
        if contextLink.isHidden {
            let size = contextLabel.fittingSize
            contextLabel.frame = CGRect(x: start, y: contextCentre - size.height / 2, width: min(size.width, available), height: size.height)
        } else {
            let size = contextLink.intrinsicContentSize
            contextLink.frame = CGRect(x: start, y: contextCentre - size.height / 2, width: min(size.width, available), height: size.height)
        }
        let rule = ProfilePaneHeadingMetrics.rule
        contextRule.frame = CGRect(x: 0, y: height - rule, width: bounds.width, height: rule)
    }
}
