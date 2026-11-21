public import AppKit

/// The measured size policy for a passive count mark. Selection changes the colours the host supplies.
nonisolated package enum CountBadgeStyle: Equatable {
    /// An empty mark with no layout footprint.
    case hidden
    /// A list or rail capsule, measured by its text and any leading glyph (DESIGN C29, SM18).
    case notification(height: CGFloat, minimumWidth: CGFloat, padding: CGFloat)
    /// The compact sidebar mention glyph alone (DESIGN C29).
    case iconOnly
    /// The 18 pt Settings pending-count capsule (DESIGN 3.24).
    case settingsCount
    /// The 8 pt Settings security dot (DESIGN 3.24).
    case settingsDot
    /// The fixed paper-plane badge flush with the invited participant's tile (huddles/037).
    case callInvitation
    /// The call stage's spoken status or elapsed time (DESIGN 3.25.4).
    case callStatus

    /// The padding on either side of the call status text.
    private static let callStatusPadding: CGFloat = 10

    /// The radius of the invitation's rounded bottom-right corner in its y-up tile.
    package static let invitationRadius: CGFloat = 4
    /// The paper plane's point size, measured against the invitation square.
    package static let invitationGlyphSize: CGFloat = 14.5

    /// The height at which the mark draws.
    package var height: CGFloat {
        switch self {
        case .hidden: 0
        case .notification(let height, _, _): height
        case .iconOnly: 14
        case .settingsCount: 18
        case .settingsDot: 8
        case .callInvitation: 26
        case .callStatus: 24
        }
    }

    /// The narrowest width at which the mark draws.
    package var minimumWidth: CGFloat {
        switch self {
        case .notification(_, let width, _): width
        case .hidden, .iconOnly, .settingsCount, .settingsDot, .callInvitation: height
        case .callStatus: 2 * padding
        }
    }

    /// The padding on either side of the content.
    package var padding: CGFloat {
        switch self {
        case .notification(_, _, let padding): padding
        case .iconOnly: 2.5
        case .settingsCount: 5
        case .callStatus: Self.callStatusPadding
        case .hidden, .settingsDot, .callInvitation: 0
        }
    }

    /// Whether the mark has no visible digits.
    fileprivate var hidesDigits: Bool {
        self == .hidden || self == .iconOnly || drawsWithoutContents
    }

    /// Marks that are meaningful even while their symbol is unavailable.
    fileprivate var drawsWithoutContents: Bool {
        self == .settingsDot || self == .callInvitation
    }

    /// Whether the visible text uses the Settings optical baseline rather than the list's native line box.
    fileprivate var usesOpticalBaseline: Bool {
        self == .settingsCount
    }
}

/// The appearance colours of the surrounding row's count mark.
package struct CountBadgeColours {
    /// The backing capsule or dot.
    package let fill: NSColor
    /// The digits and optional symbol.
    package let ink: NSColor

    /// The colours for the placement, selection and contrast.
    package init(fill: NSColor, ink: NSColor) {
        self.fill = fill
        self.ink = ink
    }
}

/// A leading symbol and its visible bounds in the AppKit image, measured in points.
package struct CountBadgeGlyph {
    /// The image to draw.
    package let image: NSImage
    /// The visible ink, in the image's y-up coordinates.
    package let ink: CGRect

    /// Supplies a symbol whose ink will be placed beside the count.
    package init(image: NSImage, ink: CGRect) {
        self.image = image
        self.ink = ink
    }
}

/// The displayed digits with the measured font and any additional line attributes.
package struct CountBadgeText {
    /// The font used for both native metrics and optical glyph placement.
    package let font: NSFont
    /// The formatted digits, with the measurement font installed.
    package let attributed: NSAttributedString

    /// Supplies the already formatted count and the typography of its role.
    package init(_ value: String, font: NSFont, attributes: [NSAttributedString.Key: Any] = [:]) {
        self.font = font
        var attributes = attributes
        attributes[.font] = font
        attributed = NSAttributedString(string: value, attributes: attributes)
    }
}

/// A passive count capsule or dot. The host owns count formatting and its row's full accessibility label.
/// The badge keeps no key stop, hover, pressed or disabled state. The host passes colours for its row's selection.
/// The one measured layout places both the glyph and the digits, and preserves the Settings optical baseline.
open class CountBadgeView: NSView {
    /// The space between the mention glyph's visible ink and the digits (DESIGN C29).
    package static let glyphGap: CGFloat = 1.5

    /// The digits' native sizing field. The Settings variant uses it for measurement and draws the glyphs optically.
    package let digitsLabel = NSTextField(labelWithString: "")
    /// The passive leading image.
    package let symbol = BadgeSymbolView()
    /// The native line break mode restored when a badge stops showing call status.
    private static let ordinaryLineBreak = NSTextField(labelWithString: "").lineBreakMode
    /// The current measured style.
    private var badgeStyle: CountBadgeStyle
    /// The leading symbol and its measured ink, if present.
    private var glyph: CountBadgeGlyph?
    /// The font used to centre the optical count, when the mark shows one.
    private var digitFont: NSFont?
    /// The passive security dot is installed only after a dot is requested.
    private var dot: DotBadgeLayer?
    /// Resolves colours when the view paints or changes appearance.
    private var colours: @MainActor (NSAppearance) -> CountBadgeColours

    /// Installs a passive mark. Supply the measured style and a palette resolver for the host's appearance.
    package init(style: CountBadgeStyle, colours: @escaping @MainActor (NSAppearance) -> CountBadgeColours) {
        badgeStyle = style
        self.colours = colours
        super.init(frame: .zero)
        wantsLayer = true
        digitsLabel.alignment = .natural
        digitsLabel.cell?.setAccessibilityElement(false)
        digitsLabel.setAccessibilityElement(false)
        addSubview(digitsLabel)
        updateAccessibility()
        isHidden = true
    }

    /// Badges are built in code only.
    public required init?(coder: NSCoder) {
        nil
    }

    /// Replaces the mark's display data. A nil string and glyph hide the badge, except for the security dot and call invitation.
    /// The call stage assigns its status capsule's frame after measuring the text.
    package func show(
        style: CountBadgeStyle, digits: CountBadgeText? = nil, glyph: CountBadgeGlyph? = nil,
        colours: (@MainActor (NSAppearance) -> CountBadgeColours)? = nil
    ) {
        if let colours {
            self.colours = colours
        }
        badgeStyle = style
        self.glyph = glyph
        digitFont = digits?.font
        digitsLabel.attributedStringValue = (style.hidesDigits ? nil : digits?.attributed) ?? NSAttributedString(string: "")
        digitsLabel.isHidden = style.usesOpticalBaseline || digitsLabel.stringValue.isEmpty
        digitsLabel.lineBreakMode = style == .callStatus ? .byTruncatingTail : Self.ordinaryLineBreak
        updateAccessibility()
        updateSymbol(glyph)
        isHidden = style == .hidden || (!style.drawsWithoutContents && (digits?.attributed.length ?? 0) == 0 && glyph == nil)
        if style != .callStatus {
            setFrameSize(fittingSize)
        }
        needsLayout = true
        needsDisplay = true
        applyColours()
    }

    /// The call status speaks its title. A passive badge delegates its meaning to the enclosing row or tile.
    private func updateAccessibility() {
        let speaksStatus = badgeStyle == .callStatus
        setAccessibilityElement(speaksStatus)
        if speaksStatus {
            setAccessibilityRole(.staticText)
        }
        setAccessibilityLabel(speaksStatus ? digitsLabel.stringValue : nil)
    }

    /// Attaches only a visible symbol. Text and dot badges keep their nonvibrant hierarchy on reuse.
    private func updateSymbol(_ glyph: CountBadgeGlyph?) {
        symbol.image = glyph?.image
        symbol.isHidden = glyph == nil
        if glyph == nil {
            symbol.removeFromSuperview()
        } else if !subviews.contains(where: { $0 === symbol }) {
            addSubview(symbol)
        }
    }

    /// The glyph's visible ink in the mark's coordinates after layout.
    package var glyphFrame: CGRect? {
        guard let glyph else {
            return nil
        }
        if badgeStyle == .callInvitation {
            let size = glyph.image.size
            return glyph.ink.offsetBy(dx: symbol.frame.midX - size.width / 2, dy: symbol.frame.midY - size.height / 2)
        }
        return glyph.ink.offsetBy(dx: symbol.frame.minX, dy: symbol.frame.minY)
    }

    /// The list digits' visible extent in the mark's coordinates after layout.
    package var digitFrame: CGRect? {
        guard !digitsLabel.isHidden else {
            return nil
        }
        let fieldPadding = (digitsLabel.frame.width - digitsWidth) / 2
        return CGRect(x: digitsLabel.frame.minX + fieldPadding, y: digitsLabel.frame.minY, width: digitsWidth, height: digitsLabel.frame.height)
    }

    /// The mark fits the measured text and symbol with their style's minimum width and padding.
    override public var fittingSize: NSSize {
        if badgeStyle.hidesDigits {
            return NSSize(width: badgeStyle.height, height: badgeStyle.height)
        }
        return NSSize(width: max(badgeStyle.minimumWidth, measuredWidth), height: badgeStyle.height)
    }

    /// The original line-field width in Settings or the measured ink width in the list and rail.
    private var measuredWidth: CGFloat {
        switch badgeStyle {
        case .settingsCount: digitsLabel.intrinsicContentSize.width + 2 * badgeStyle.padding
        case .callStatus: ceil(digitsLabel.fittingSize.width) + 2 * badgeStyle.padding
        default: (contentWidth + 2 * badgeStyle.padding).rounded(.up)
        }
    }

    /// The count text's width excluding the native field's line-fragment padding.
    private var digitsWidth: CGFloat {
        digitsLabel.stringValue.isEmpty ? 0 : digitsLabel.attributedStringValue.size().width
    }

    /// The gap is present only when both pieces of the mark have visible content.
    private var gap: CGFloat {
        glyph != nil && !digitsLabel.stringValue.isEmpty ? CountBadgeView.glyphGap : 0
    }

    /// The full width of the ink before the capsule's padding.
    private var contentWidth: CGFloat {
        (glyph?.ink.width ?? 0) + gap + digitsWidth
    }

    /// Positions both visible pieces about the mark's centre.
    override public func layout() {
        super.layout()
        if badgeStyle == .callStatus {
            layoutStatus()
        } else {
            layoutBadge()
        }
        layer?.cornerRadius = badgeStyle == .callInvitation ? 0 : bounds.height / 2
        applyColours()
    }

    /// Uses the status capsule's assigned width so a long label truncates inside both padding edges.
    private func layoutStatus() {
        let height = ceil(digitsLabel.fittingSize.height)
        let padding = badgeStyle.padding
        digitsLabel.frame = CGRect(
            x: padding, y: ((bounds.height - height) / 2).rounded(), width: max(0, bounds.width - 2 * padding), height: height)
    }

    /// Keeps count and symbol placements on their measured ink centre.
    private func layoutBadge() {
        digitsLabel.sizeToFit()
        var x = (bounds.width - contentWidth) / 2
        if badgeStyle == .callInvitation {
            symbol.frame = bounds
        } else if let glyph {
            let size = glyph.image.size
            symbol.frame = CGRect(x: x - glyph.ink.minX, y: (bounds.height - size.height) / 2, width: size.width, height: size.height)
            x += glyph.ink.width + gap
        }
        let fieldPadding = (digitsLabel.frame.width - digitsWidth) / 2
        digitsLabel.frame.origin = CGPoint(x: x - fieldPadding, y: (bounds.height - digitsLabel.frame.height) / 2)
    }

    /// The spoken status uses its native label's hit area. Passive marks pass clicks to the row or tile.
    override public func hitTest(_ point: NSPoint) -> NSView? {
        badgeStyle == .callStatus ? super.hitTest(point) : nil
    }

    /// A change of appearance refreshes the selected role colours as well as the backing layer.
    override public func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyColours()
        needsDisplay = true
    }

    /// Optically centres Settings digits or fills the invitation's one-corner shape.
    override public func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard let context = NSGraphicsContext.current?.cgContext else {
            return
        }
        if let invitationOutline {
            context.addPath(invitationOutline)
            context.setFillColor(colours(effectiveAppearance).fill.cgColor)
            context.fillPath()
            return
        }
        guard badgeStyle.usesOpticalBaseline, !digitsLabel.stringValue.isEmpty, let font = digitFont else {
            return
        }
        let ink = colours(effectiveAppearance).ink
        let text = NSAttributedString(string: digitsLabel.stringValue, attributes: [.font: font, .foregroundColor: ink])
        let line = CTLineCreateWithAttributedString(text)
        let inkBounds = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
        context.saveGState()
        context.textMatrix = .identity
        context.textPosition = CGPoint(x: bounds.midX - inkBounds.midX, y: bounds.midY - font.capHeight / 2)
        CTLineDraw(line, context)
        context.restoreGState()
    }

    /// The invitation's tile clips its own top corner. The badge rounds only its bottom-right corner.
    package var invitationOutline: CGPath? {
        guard badgeStyle == .callInvitation else {
            return nil
        }
        let rect = bounds
        let corner = min(CountBadgeStyle.invitationRadius, rect.width / 2, rect.height / 2)
        let shape = CGMutablePath()
        shape.move(to: CGPoint(x: rect.minX, y: rect.minY))
        shape.addLine(to: CGPoint(x: rect.maxX - corner, y: rect.minY))
        shape.addArc(tangent1End: CGPoint(x: rect.maxX, y: rect.minY), tangent2End: CGPoint(x: rect.maxX, y: rect.maxY), radius: corner)
        shape.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
        shape.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
        shape.closeSubpath()
        return shape
    }

    /// Resolves the fill and ink for all render paths from the same palette.
    private func applyColours() {
        let colours = colours(effectiveAppearance)
        let fill = colours.fill.cgColor
        layer?.backgroundColor = badgeStyle.drawsWithoutContents ? nil : fill
        digitsLabel.textColor = colours.ink
        symbol.contentTintColor = colours.ink
        if badgeStyle == .settingsDot {
            let mark = dot ?? installDot()
            mark.show(.disc, in: bounds, colour: fill)
            mark.isHidden = false
        } else {
            dot?.isHidden = true
        }
    }

    /// Adds the dot renderer without mounting another view in the Settings list.
    private func installDot() -> DotBadgeLayer {
        let mark = DotBadgeLayer()
        layer?.addSublayer(mark)
        dot = mark
        return mark
    }
}

/// The mark's glyph has no accessible name. Its enclosing control announces the meaning of the mark.
package final class BadgeSymbolView: NSImageView {
    /// An image whose AppKit cell is also hidden from accessibility.
    override package init(frame: NSRect) {
        super.init(frame: frame)
        cell?.setAccessibilityElement(false)
    }

    /// Marks are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// The row or tile is the only accessibility element.
    override package func isAccessibilityElement() -> Bool {
        false
    }

    /// The system glyph name is decorative.
    override package func accessibilityLabel() -> String? {
        nil
    }
}
