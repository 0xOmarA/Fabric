package import AppKit

/// The date pill and divider measurements (DESIGN C45, SM41). The transcript supplies its date divider token.
nonisolated package struct DatePillMetrics {
    /// The height the divider occupies in the document.
    package let dividerHeight: CGFloat
    /// The pill's height, including its edge.
    package let pillHeight: CGFloat
    /// The size and slot width of the chevron.
    package static let chevronSide: CGFloat = 7
    /// The width of the divider rule and pill edge.
    static let ruleHeight: CGFloat = 1
    /// The distance from the leading edge to the label.
    static let labelInset: CGFloat = 15
    /// The space between the label and chevron.
    static let labelChevronGap: CGFloat = 7
    /// The distance from the chevron to the trailing edge.
    static let endInset: CGFloat = 10
    /// The allowance beyond the measured label width.
    static let labelWidthAllowance: CGFloat = 1
    /// The allowance beyond the font's typographic height.
    static let labelHeightAllowance: CGFloat = 2

    /// Takes the divider and pill heights from the transcript's measured token.
    package init(dividerHeight: CGFloat, pillHeight: CGFloat) {
        self.dividerHeight = dividerHeight
        self.pillHeight = pillHeight
    }

    /// The pill is centred on the date divider's rule.
    package var inlineTop: CGFloat { (dividerHeight - pillHeight) / 2 }

    /// The divider's rule in a column of the proposed width.
    package func rule(width: CGFloat) -> CGRect {
        CGRect(x: 0, y: (dividerHeight - Self.ruleHeight) / 2, width: width, height: Self.ruleHeight)
    }

    /// Whether the inline pill clears the top strip taken by transcript controls.
    package func inlineClearsCover(separatorTop: CGFloat, viewportTop: CGFloat, cover: CGFloat) -> Bool {
        separatorTop + inlineTop >= viewportTop + cover
    }

    /// The sticky pill's top in viewport coordinates. The next day pushes the pill out of the viewport.
    package func stickyTop(separatorTop: CGFloat, nextSeparatorTop: CGFloat?, viewportTop: CGFloat) -> CGFloat? {
        guard separatorTop < viewportTop else {
            return nil
        }
        let top = nextSeparatorTop.map { min(inlineTop, $0 - viewportTop - pillHeight) } ?? inlineTop
        return top + pillHeight > 0 ? top : nil
    }
}

/// The shadow resolved for the current appearance. Increased contrast can omit it.
package struct DatePillShadow {
    /// The shadow's displacement in a flipped graphics context.
    package let offset: CGSize
    /// The shadow's blur radius.
    package let blur: CGFloat
    /// The shadow colour with its alpha.
    package let colour: NSColor

    /// Creates a shadow from resolved design tokens.
    package init(offset: CGSize, blur: CGFloat, colour: NSColor) {
        self.offset = offset
        self.blur = blur
        self.colour = colour
    }
}

/// The date pill's colours in the drawing appearance.
package struct DatePillPalette {
    /// The day and chevron ink.
    package let ink: NSColor
    /// The capsule fill.
    package let fill: NSColor
    /// The capsule edge and divider rule.
    package let edge: NSColor
    /// The optional capsule shadow.
    package let shadow: DatePillShadow?

    /// Creates the palette from the host's design tokens.
    package init(ink: NSColor, fill: NSColor, edge: NSColor, shadow: DatePillShadow? = nil) {
        self.ink = ink
        self.fill = fill
        self.edge = edge
        self.shadow = shadow
    }
}

/// One measured date pill in its host's flipped coordinates. Layout, painting and collision checks use these frames.
nonisolated package struct DatePillLayout: Equatable {
    /// The label already formatted for the day and locale.
    package let label: String
    /// The capsule including the edge.
    package let frame: CGRect
    /// The label's line rectangle.
    package let labelFrame: CGRect
    /// The chevron slot.
    package let chevronFrame: CGRect
    /// The direction used to place the label and chevron.
    package let direction: NSUserInterfaceLayoutDirection
}

/// The date pill's placements. An inline divider can keep its rule while a viewport overlay covers or replaces its pill.
nonisolated package enum DatePillPresentation: Equatable {
    /// The rule and, when supplied, the inline pill.
    case divider(rule: CGRect, pill: DatePillLayout?)
    /// The pill alone, clipped at the viewport edge.
    case sticky(DatePillLayout)
    /// Neither the rule nor the pill.
    case hidden

    /// The layout this placement draws, if any.
    package var pill: DatePillLayout? {
        switch self {
        case .divider(_, let layout): layout
        case .sticky(let layout): layout
        case .hidden: nil
        }
    }
}

/// Displays the date in either placement. The enclosing divider row supplies the accessibility label.
/// The pill is passive and takes no click. AppKit callers give it a frame and use its measured pill for occlusion.
package final class DatePillView: NSView {
    /// The component's measurements.
    package let metrics: DatePillMetrics
    /// The font used for measurement and drawing.
    private let font: NSFont
    /// The configured chevron image.
    private let chevron: NSImage?
    /// Resolves all date ink at draw time.
    private let palette: (NSAppearance) -> DatePillPalette
    /// The most recent presentation.
    package private(set) var presentation = DatePillPresentation.hidden

    /// Creates a hidden date with the host's design styles.
    package init(metrics: DatePillMetrics, font: NSFont, chevron: NSImage?, palette: @escaping (NSAppearance) -> DatePillPalette) {
        self.metrics = metrics
        self.font = font
        self.chevron = chevron
        self.palette = palette
        super.init(frame: .zero)
        isHidden = true
        setAccessibilityElement(false)
    }

    /// Created by its host, with design styles.
    package required init?(coder: NSCoder) { nil }

    /// Layout starts at the top.
    override package var isFlipped: Bool { true }

    /// The date shown in this placement, if any.
    package var label: String? { presentation.pill?.label }

    /// The date passes clicks to the enclosing row or to the rows below it.
    override package func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// Measures the inline divider in the view's bounds. A nil label keeps the rule alone.
    package func divider(label: String?) -> DatePillPresentation {
        .divider(rule: metrics.rule(width: bounds.width), pill: label.map { measure(label: $0, top: metrics.inlineTop) })
    }

    /// Measures the label and positions the pill in the view's bounds. Use the result for both occlusion and display.
    package func measure(label: String, top: CGFloat) -> DatePillLayout {
        let labelWidth = ceil((label as NSString).size(withAttributes: [.font: font]).width) + DatePillMetrics.labelWidthAllowance
        let labelHeight = ceil(font.ascender - font.descender)
        let width = DatePillMetrics.labelInset + labelWidth + DatePillMetrics.labelChevronGap
            + DatePillMetrics.chevronSide + DatePillMetrics.endInset
        let pill = CGRect(x: ((bounds.width - width) / 2).rounded(), y: top, width: width, height: metrics.pillHeight)
        let line = CGRect(
            x: pill.minX + DatePillMetrics.labelInset, y: pill.midY - labelHeight / 2, width: labelWidth,
            height: labelHeight + DatePillMetrics.labelHeightAllowance)
        let glyph = CGRect(
            x: line.maxX + DatePillMetrics.labelChevronGap, y: pill.minY, width: DatePillMetrics.chevronSide, height: pill.height)
        return DatePillLayout(
            label: label, frame: mirrored(pill), labelFrame: mirrored(line), chevronFrame: mirrored(glyph),
            direction: userInterfaceLayoutDirection)
    }

    /// Replaces the measured presentation at the same view identity.
    package func show(_ presentation: DatePillPresentation) {
        guard presentation != self.presentation else {
            return
        }
        self.presentation = presentation
        isHidden = presentation == .hidden
        if case .sticky = presentation {
            clipsToBounds = true
        } else {
            clipsToBounds = false
        }
        needsDisplay = true
    }

    /// Ink follows the effective appearance, including while the view is reused.
    override package func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    /// Paints the divider rule and pill in that order, using the measured rectangles.
    override package func draw(_ dirtyRect: NSRect) {
        let colours = palette(NSAppearance.currentDrawing())
        if case .divider(let rule, _) = presentation {
            colours.edge.setFill()
            NSBezierPath(rect: rule).fill()
        }
        guard let pill = presentation.pill else {
            return
        }
        drawShell(at: pill.frame, colours: colours)
        drawChevron(at: pill.chevronFrame, ink: colours.ink)
        drawLabel(pill, ink: colours.ink)
    }

    /// Reflects a left-to-right frame when the host lays out from the right.
    private func mirrored(_ rect: CGRect) -> CGRect {
        guard userInterfaceLayoutDirection == .rightToLeft else {
            return rect
        }
        return CGRect(x: bounds.width - rect.maxX, y: rect.minY, width: rect.width, height: rect.height)
    }

    /// Fills the capsule and draws the edge inside its measured bounds.
    private func drawShell(at frame: CGRect, colours: DatePillPalette) {
        let radius = frame.height / 2
        let halfEdge = DatePillMetrics.ruleHeight / 2
        let shell = NSBezierPath(roundedRect: frame, xRadius: radius, yRadius: radius)
        colours.fill.setFill()
        if let shadow = colours.shadow, let context = NSGraphicsContext.current?.cgContext {
            context.saveGState()
            context.setShadow(offset: shadow.offset, blur: shadow.blur, color: shadow.colour.cgColor)
            shell.fill()
            context.restoreGState()
        }
        shell.fill()
        colours.edge.setStroke()
        let inset = frame.insetBy(dx: halfEdge, dy: halfEdge)
        let insideRadius = max(radius - halfEdge, 0)
        let edge = NSBezierPath(roundedRect: inset, xRadius: insideRadius, yRadius: insideRadius)
        edge.lineWidth = DatePillMetrics.ruleHeight
        edge.stroke()
    }

    /// Centres the template chevron at its measured slot and resolves the tint.
    private func drawChevron(at frame: CGRect, ink: NSColor) {
        guard let chevron else {
            return
        }
        let size = chevron.size
        let target = CGRect(x: frame.midX - size.width / 2, y: frame.midY - size.height / 2, width: size.width, height: size.height)
        let tinted = NSImage(size: size, flipped: false) { rect in
            chevron.draw(in: rect)
            ink.set()
            rect.fill(using: .sourceAtop)
            return true
        }
        tinted.draw(in: target, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    }

    /// Draws the day at the leading edge of its measured line.
    private func drawLabel(_ pill: DatePillLayout, ink: NSColor) {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingTail
        paragraph.alignment = pill.direction == .rightToLeft ? .right : .left
        let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: ink, .paragraphStyle: paragraph]
        (pill.label as NSString).draw(with: pill.labelFrame, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], attributes: attributes)
    }
}
