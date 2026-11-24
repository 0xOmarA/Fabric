public import AppKit

/// The call's docked bar, its title, Show Call Window and Leave.
open class DockedCallBar: NSView {
    /// The outlined headphones.
    package let glyph = NSImageView()
    /// The call's visible title.
    package let title = NSTextField(labelWithString: "")
    /// The native pop-out button.
    private let popOut: NSButton
    /// The call's Leave button.
    private let leave: NSButton
    /// The width Leave needs for its localized title and bezel.
    private let fittingLeaveWidth: () -> CGFloat
    /// Resolves the appearance of the bar, pop-out plate and labels.
    private let colours: (NSAppearance) -> (bar: NSColor, tile: NSColor, ink: NSColor)
    /// Whether the bar has started leaving.
    package private(set) var isLeaving = false

    /// Uses the title and controls that belong to the current call.
    package init(
        height: CGFloat, identifier: NSUserInterfaceItemIdentifier, font: NSFont, headphones: NSImage?,
        popOut: NSButton, leave: NSButton, fittingLeaveWidth: @escaping () -> CGFloat,
        colours: @escaping (NSAppearance) -> (NSColor, NSColor, NSColor)
    ) {
        self.popOut = popOut
        self.leave = leave
        self.fittingLeaveWidth = fittingLeaveWidth
        self.colours = colours
        super.init(frame: CGRect(x: 0, y: 0, width: DockedCallMetrics.initialWidth, height: height))
        wantsLayer = true
        self.identifier = identifier
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        glyph.imageScaling = .scaleNone
        glyph.image = headphones
        glyph.setAccessibilityElement(false)
        glyph.cell?.setAccessibilityElement(false)
        title.font = font
        title.lineBreakMode = .byTruncatingTail
        title.setAccessibilityElement(false)
        title.cell?.setAccessibilityElement(false)
        popOut.wantsLayer = true
        popOut.layer?.cornerRadius = DockedCallMetrics.popOutRadius
        popOut.layer?.cornerCurve = .continuous
        [glyph, title, popOut, leave].forEach(addSubview)
        paint()
    }

    /// The call bar is configured in code.
    public required init?(coder: NSCoder) { nil }

    /// Updates the call title and its full accessible announcement.
    package func showTitle(_ title: String, spoken: String) {
        self.title.stringValue = title
        setAccessibilityLabel(spoken)
        needsLayout = true
    }

    /// The visible title yields room to the two trailing actions.
    override public func layout() {
        super.layout()
        let inset = DockedCallMetrics.inset
        let side = DockedCallMetrics.controlSide
        let glyphSize = glyph.image?.size ?? .zero
        glyph.frame = CGRect(x: inset, y: center(glyphSize.height), width: glyphSize.width, height: glyphSize.height)
        let leaveWidth = max(fittingLeaveWidth(), DockedCallMetrics.leaveWidth)
        let trailing = bounds.width - inset
        leave.frame = CGRect(x: trailing - leaveWidth, y: center(side), width: leaveWidth, height: side)
        let popOutX = leave.frame.minX - DockedCallMetrics.controlGap - side
        popOut.frame = CGRect(x: popOutX, y: center(side), width: side, height: side)
        let titleX = glyph.frame.maxX + DockedCallMetrics.titleGap
        let textHeight = ceil(title.fittingSize.height)
        title.frame = CGRect(x: titleX, y: center(textHeight), width: max(0, popOutX - inset - titleX), height: textHeight)
    }

    /// Vertically centers a child on whole points.
    private func center(_ height: CGFloat) -> CGFloat { ((bounds.height - height) / 2).rounded() }

    /// Refreshes the bar's colours in the new appearance.
    override public func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        paint()
    }

    /// Resolves the solid bar and tile, plus the icon and title inks.
    private func paint() {
        let roles = colours(effectiveAppearance)
        layer?.backgroundColor = roles.bar.cgColor
        popOut.layer?.backgroundColor = roles.tile.cgColor
        title.textColor = roles.ink
        glyph.contentTintColor = roles.ink
        popOut.contentTintColor = roles.ink
    }

    /// Ends the bar's commands and VoiceOver reach before it is removed.
    package func leaveBar() {
        isLeaving = true
        alphaValue = 0
        subviews.forEach { $0.isHidden = true }
        setAccessibilityElement(false)
    }

    /// The leaving bar leaves clicks to the underlying window.
    override public func hitTest(_ point: NSPoint) -> NSView? {
        isLeaving ? nil : super.hitTest(point)
    }
}
