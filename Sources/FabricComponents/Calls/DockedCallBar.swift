public import AppKit

/// The call's docked bar keeps its capture status and actions visible outside the call window.
open class DockedCallBar: ProgrammaticView {
    /// The outlined headphones.
    package let glyph = NSImageView()
    /// The call's visible title.
    package let title = NSTextField(labelWithString: "")
    package let status = NSTextField(labelWithString: "")
    private let titleFont: NSFont
    private let compactFont: NSFont
    /// The native pop-out button.
    private let popOut: NSButton
    private let leave: NSButton
    private let stopSharing: NSButton
    private let actionWidths: () -> (leave: CGFloat, stop: CGFloat)
    /// Resolves the appearance of the bar, pop-out plate and labels.
    private let colours: (NSAppearance) -> (bar: NSColor, tile: NSColor, ink: NSColor)
    /// Whether the bar has started leaving.
    package private(set) var isLeaving = false

    /// Uses the title and controls that belong to the current call.
    package init(
        height: CGFloat, identifier: NSUserInterfaceItemIdentifier, font: NSFont, statusFont: NSFont, headphones: NSImage?,
        popOut: NSButton, leave: NSButton, stopSharing: NSButton, actionWidths: @escaping () -> (leave: CGFloat, stop: CGFloat),
        colours: @escaping (NSAppearance) -> (NSColor, NSColor, NSColor)
    ) {
        self.popOut = popOut
        self.leave = leave
        self.stopSharing = stopSharing
        self.actionWidths = actionWidths
        titleFont = font
        compactFont = NSFont(descriptor: font.fontDescriptor, size: 14) ?? font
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
        status.font = statusFont
        for label in [title, status] {
            label.lineBreakMode = .byTruncatingTail
            label.setAccessibilityElement(false)
            label.cell?.setAccessibilityElement(false)
        }
        popOut.wantsLayer = true
        popOut.layer?.cornerRadius = DockedCallMetrics.popOutRadius
        popOut.layer?.cornerCurve = .continuous
        [glyph, title, status, stopSharing, popOut, leave].forEach(addSubview)
        paint()
    }

    /// Updates the call title and its full accessible announcement.
    package func showTitle(_ title: String, status: String, sharing: Bool, spoken: String) {
        self.title.stringValue = title
        self.status.stringValue = status
        self.status.isHidden = status.isEmpty
        stopSharing.isHidden = !sharing
        stopSharing.isEnabled = sharing
        setAccessibilityLabel(spoken)
        needsLayout = true
    }

    /// Pop Out and Leave stay in place when a share stops.
    override public func layout() {
        super.layout()
        let inset = DockedCallMetrics.inset
        let side = DockedCallMetrics.controlSide
        let glyphSize = glyph.image?.size ?? .zero
        glyph.frame = CGRect(x: inset, y: center(glyphSize.height), width: glyphSize.width, height: glyphSize.height)
        let widths = actionWidths()
        let leaveWidth = max(widths.leave, DockedCallMetrics.leaveWidth)
        let trailing = bounds.width - inset
        leave.frame = CGRect(x: trailing - leaveWidth, y: center(side), width: leaveWidth, height: side)
        let popOutX = leave.frame.minX - DockedCallMetrics.controlGap - side
        popOut.frame = CGRect(x: popOutX, y: center(side), width: side, height: side)
        let stopX = popOutX - DockedCallMetrics.controlGap - widths.stop
        stopSharing.frame = CGRect(x: stopX, y: center(side), width: widths.stop, height: side)
        let titleX = glyph.frame.maxX + DockedCallMetrics.titleGap
        let width = max(0, (stopSharing.isHidden ? popOutX : stopX) - inset - titleX)
        let font = width < 200 ? compactFont : titleFont
        if title.font != font { title.font = font }
        let textHeight = ceil(title.fittingSize.height)
        let statusHeight = status.isHidden ? 0 : ceil(status.fittingSize.height)
        let bottom = center(textHeight + statusHeight)
        title.frame = CGRect(x: titleX, y: bottom + statusHeight, width: width, height: textHeight)
        status.frame = CGRect(x: titleX, y: bottom, width: width, height: statusHeight)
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
        status.textColor = roles.ink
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
