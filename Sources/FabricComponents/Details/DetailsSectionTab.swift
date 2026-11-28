public import AppKit

/// The details section labels, badges and menu-to-tab geometry in DESIGN §3.13.2.
nonisolated package enum DetailsSectionTabMetrics {
    /// The diameter of the outstanding request mark.
    package static let requestDot: CGFloat = 6
    /// The reserve after the member count for the request mark.
    package static let requestReserve: CGFloat = 10
    /// Size of the Settings upgrade symbol's attachment box.
    package static let upgradeBox: CGFloat = 12
    /// Aligns the upgrade symbol with the label's baseline.
    package static let upgradeOffset: CGFloat = -1
}

/// A native details tab with an optional count, status symbol and request badge.
open class DetailsSectionTab: ActionButtonView {
    /// Resolves the selected and resting tab roles in the current appearance.
    package struct Palette {
        /// The tab name's normal ink.
        package let normal: NSColor
        /// The selected and reached name.
        package let active: NSColor
        /// Colour of the count and upgrade details.
        package let detail: NSColor
        /// The request mark.
        package let badge: NSColor

        /// The four semantic colours the title needs.
        package init(normal: NSColor, active: NSColor, detail: NSColor, badge: NSColor) {
            self.normal = normal
            self.active = active
            self.detail = detail
            self.badge = badge
        }
    }

    /// The original title, independent of AppKit’s attributed title.
    private let name: String
    /// The tab typography.
    private let fonts: (name: NSFont, count: NSFont)
    /// The separately styled count.
    private let count: String?
    /// The symbol after Settings when the host can recommend an upgrade.
    private let upgrade: NSImage?
    /// Whether requests need a mark.
    private let requestsWait: Bool
    /// The decorative request mark, explained by the accessible label.
    private let badge = DotBadgeLayer()
    /// The resolved foreground roles.
    private let palette: (NSAppearance) -> Palette
    /// Whether the current sheet section uses this tab.
    package var isSelected = false {
        didSet { needsLayout = true }
    }
    /// Whether the pointer reaches this tab's native control.
    package var isHovered = false {
        didSet { needsDisplay = true }
    }

    /// The tab's cell takes a click anywhere in the tab's frame (B-118): a borderless button's own cell takes only its
    /// title's ink, so a click on the underline's place, inside the tab, chose nothing.
    override open class var cellClass: AnyClass? {
        get { WholeFrameTabCell.self }
        set {}
    }

    /// Creates the measured tab from a gated section's name and status facts.
    package init(
        title: String, count: String?, upgrade: NSImage?, requestsWait: Bool, font: NSFont, countFont: NSFont,
        palette: @escaping (NSAppearance) -> Palette
    ) {
        name = title
        self.fonts = (font, countFont)
        self.count = count
        self.upgrade = upgrade
        self.requestsWait = requestsWait
        self.palette = palette
        super.init(frame: .zero)
        self.title = title
        isBordered = false
        setButtonType(.radio)
        imagePosition = .noImage
        wantsLayer = true
        layer?.addSublayer(badge)
    }

    /// The tabs are constructed from the current sections.
    public required init?(coder: NSCoder) { nil }

    /// The first title ink follows selection or pointer reach.
    package var drawnNameColour: NSColor? {
        let colours = palette(effectiveAppearance)
        return isSelected || isHovered ? colours.active : colours.normal
    }

    /// A fixed single line of title, optional count, and optional upgrade symbol.
    private func titleString() -> NSAttributedString {
        let colours = palette(effectiveAppearance)
        let ink = isSelected || isHovered ? colours.active : colours.normal
        let line = NSMutableAttributedString(string: name, attributes: [.font: fonts.name, .foregroundColor: ink])
        if let count {
            line.append(NSAttributedString(string: " " + count, attributes: [.font: fonts.count, .foregroundColor: colours.detail]))
        }
        if let upgrade {
            let attachment = NSTextAttachment()
            attachment.image = upgrade
            let side = DetailsSectionTabMetrics.upgradeBox
            attachment.bounds = CGRect(x: 0, y: DetailsSectionTabMetrics.upgradeOffset, width: side, height: side)
            line.append(NSAttributedString(string: " "))
            line.append(NSAttributedString(attachment: attachment))
            line.addAttribute(.foregroundColor, value: colours.detail, range: NSRange(location: line.length - 1, length: 1))
        }
        return line
    }

    /// Measures the same title that the tab draws.
    package var fittingWidth: CGFloat {
        titleString().size().width.rounded(.up) + (requestsWait ? DetailsSectionTabMetrics.requestReserve : 0)
    }

    /// Updates native selection and the shared request badge.
    override open func layout() {
        super.layout()
        attributedTitle = titleString()
        state = isSelected ? .on : .off
        setAccessibilityValue(isSelected)
        cell?.setAccessibilityValue(isSelected)
        badge.isHidden = !requestsWait
        if requestsWait {
            let side = DetailsSectionTabMetrics.requestDot
            badge.show(.disc, in: CGRect(x: bounds.width - side, y: (bounds.height - side) / 2, width: side, height: side),
                       colour: palette(effectiveAppearance).badge.cgColor)
        }
    }

    /// Places the title's own line at the start of its tab slot, the name's capitals on the tab's middle (the owner's
    /// reports of 2026-11-22: the line's box was centred, which put the capitals off the middle by the font's descent).
    override public func draw(_ dirtyRect: NSRect) {
        let line = titleString()
        let font = fonts.name
        let middle = font.ascender - font.capHeight / 2
        let top = isFlipped ? bounds.midY - middle : bounds.midY + middle - line.size().height
        line.draw(at: CGPoint(x: 0, y: (top * 2).rounded() / 2))
    }

    /// The tab title and dot resolve from the active appearance.
    override public func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsLayout = true
    }
}

/// A tab's cell: a click anywhere in the cell's frame is on it and tracks, as on a bordered button.
final class WholeFrameTabCell: NSButtonCell {
    /// The whole frame is the content and the tracking area.
    override func hitTest(for event: NSEvent, in cellFrame: NSRect, of controlView: NSView) -> NSCell.HitResult {
        cellFrame.contains(controlView.convert(event.locationInWindow, from: nil)) ? [.contentArea, .trackableArea] : []
    }
}
