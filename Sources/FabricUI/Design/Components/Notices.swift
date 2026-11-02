package import AppKit
internal import FabricStrings

/// A banner's kind (DESIGN.md C37): there is no red banner.
nonisolated package enum BannerKind: Sendable, Hashable, CaseIterable {
    /// A condition that stops or limits the account.
    case warning
    /// An announcement.
    case info

    /// The glyph (2.8: 20 pt, hierarchical).
    package var symbol: SymbolUse {
        switch self {
        case .warning: SymbolUse(.exclamationmarkTriangleFill, 20, rendering: .hierarchical)
        case .info: SymbolUse(.infoCircleFill, 20, rendering: .hierarchical)
        }
    }

    /// The fill.
    package var fill: ColourRole {
        switch self {
        case .warning: .bannerWarningFill
        case .info: .bannerInfoFill
        }
    }

    /// The glyph's role.
    package var glyph: ColourRole {
        switch self {
        case .warning: .bannerWarningGlyph
        case .info: .bannerInfoGlyph
        }
    }
}

/// What a banner says (C37): W14.13 fills it from ES's `BannerContent` and `BannerCopy`.
@MainActor
package struct BannerText {
    /// The title, two lines at most.
    package let title: String
    /// The body, three lines at most.
    package let body: String
    /// The server's own words ("example.org says: …"), two lines at most.
    package let quote: String?

    /// A banner's text.
    package init(title: String, body: String, quote: String? = nil) {
        self.title = title
        self.body = body
        self.quote = quote
    }
}

/// The tier-3 banner card of C37: a 12 pt continuous-corner rectangle in the kind's fill, the glyph at 20 pt, the
/// title in 13 pt Bold `bodyText`, the body in 13/18 pt `bodyText`, an optional quote in 12.5/17 pt `metaText`, system
/// push buttons trailing (never glass, no key equivalent, so a banner never takes Return from the composer), and an
/// optional close button. Below 560 pt of width the buttons move to a row under the text.
package final class BannerCardView: NSView {
    /// The kind.
    package let kind: BannerKind
    /// The glyph.
    package let glyph = NSImageView()
    /// The title.
    package let titleLabel: NSTextField
    /// The body.
    package let bodyLabel: NSTextField
    /// The quote.
    package let quoteLabel: NSTextField?
    /// The buttons, the main action last.
    package let buttons: [NSButton]
    /// The close button, where 3.20 makes the banner dismissible.
    package let closeButton: ContentButton?
    /// The display options' contrast (a 1 pt `hairline` edge under Increase Contrast).
    package let contrast: ContrastSetting
    /// Keeps the buttons' targets alive.
    private var targets: [ClosureButtonTarget] = []
    /// The Increase Contrast `hairline` edge, drawn inside the card's outline.
    private let edge = InsideEdgeLayer()

    /// A banner of `kind`.
    package init(kind: BannerKind, text: BannerText, actions: [StateAction], close: StateAction?, contrast: ContrastSetting = .standard, appearance: DesignAppearance) {
        self.kind = kind
        self.contrast = contrast
        let appearance = DesignAppearance(appearance.appearance, contrast: contrast)
        titleLabel = stateLabel(text.title, role: .bannerTitle, colour: .fixed(.bodyText), appearance: appearance, lines: 2, alignment: .natural)
        bodyLabel = stateLabel(text.body, role: .bannerBody, colour: .fixed(.bodyText), appearance: appearance, lines: 3, alignment: .natural)
        quoteLabel = text.quote.map { stateLabel($0, role: .bannerQuote, colour: .fixed(.metaText), appearance: appearance, lines: 2, alignment: .natural) }
        var targets: [ClosureButtonTarget] = []
        buttons = actions.map { statePushButton($0, size: .regular, appearance: appearance, targets: &targets) }
        closeButton = close.map { action in
            let button = ContentButton(symbol: SymbolUse(.xmark, 11), label: action.title, ink: .metaText)
            let target = ClosureButtonTarget(action.perform)
            targets.append(target)
            button.target = target
            button.action = #selector(ClosureButtonTarget.run(_:))
            return button
        }
        self.targets = targets
        super.init(frame: CGRect(x: 0, y: 0, width: 640, height: 80))
        wantsLayer = true
        glyph.image = FabricSymbol.image(kind.symbol)
        glyph.setAccessibilityElement(false)
        for view in [glyph, titleLabel, bodyLabel] + [quoteLabel].compactMap({ $0 }) + buttons + ([closeButton].compactMap({ $0 }) as [NSView]) {
            addSubview(view)
        }
        for button in buttons {
            button.keyEquivalent = ""
        }
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel(text.title)
        applyColours()
    }

    /// Banners are never decoded from archives.
    package required init?(coder: NSCoder) {
        nil
    }

    /// Top-left coordinates.
    override package var isFlipped: Bool {
        true
    }

    /// Below this width the buttons move under the text (`bannerButtonsMoveUnderTheTextWhenNarrow`).
    package static let narrowWidth: CGFloat = 560

    /// Whether the buttons sit under the text at the current width.
    package var buttonsUnderText: Bool {
        bounds.width < Self.narrowWidth
    }

    /// The banner's height for its width.
    package func height(forWidth width: CGFloat) -> CGFloat {
        setFrameSize(NSSize(width: width, height: frame.height))
        layoutSubtreeIfNeeded()
        layout()
        return contentBottom + 12
    }

    /// The lowest point of the content, from the last layout.
    private var contentBottom: CGFloat = 0

    /// Lays out 12 pt top and bottom, 14 pt leading, 12 pt trailing (36 pt with a close button), the glyph, 12 pt,
    /// then the text column; buttons trailing beside the text, or under it when narrow.
    override package func layout() {
        super.layout()
        let leading: CGFloat = 14, trailing: CGFloat = closeButton == nil ? 12 : 36, top: CGFloat = 12
        let glyphSide = MetricToken.banner.numbers.last ?? 20
        glyph.frame = CGRect(x: leading, y: top, width: glyphSide, height: glyphSide)
        let textX = leading + glyphSide + 12
        let buttonsWidth = buttons.map(\.frame.width).reduce(0, +) + CGFloat(max(0, buttons.count - 1)) * 8
        let besideText = !buttonsUnderText && !buttons.isEmpty
        let textWidth = max(40, bounds.width - textX - trailing - (besideText ? buttonsWidth + 12 : 0))
        var y = top
        for label in [titleLabel, bodyLabel] + [quoteLabel].compactMap({ $0 }) {
            let size = label.sizeThatFits(CGSize(width: textWidth, height: .greatestFiniteMagnitude))
            label.frame = CGRect(x: textX, y: y, width: textWidth, height: size.height.rounded(.up))
            y += size.height.rounded(.up) + 2
        }
        let textBottom = y - 2
        var x = bounds.width - trailing - buttonsWidth
        let buttonY: CGFloat
        if besideText {
            let height = buttons.map(\.frame.height).max() ?? 0
            buttonY = ((top + textBottom) / 2 - height / 2).rounded()
            contentBottom = textBottom
        } else {
            buttonY = textBottom + 10
            contentBottom = buttons.isEmpty ? textBottom : buttonY + (buttons.map(\.frame.height).max() ?? 0)
        }
        for button in buttons {
            button.frame.origin = CGPoint(x: x, y: buttonY)
            x += button.frame.width + 8
        }
        closeButton?.frame = CGRect(x: bounds.width - 8 - 20, y: 8, width: 20, height: 20)
        applyColours()
    }

    /// Re-resolves colours.
    override package func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyColours()
    }

    /// The fill, the glyph's colour and the Increase Contrast edge.
    private func applyColours() {
        let appearance = DesignAppearance(effectiveAppearance, contrast: contrast)
        let card = FabricColor.resolved(.cardBackground, in: appearance)
        layer?.backgroundColor = FabricColor.resolved(kind.fill, in: appearance).over(card).color.cgColor
        layer?.cornerRadius = FabricMetric[.bannerRadius]
        layer?.cornerCurve = .continuous
        layer?.borderWidth = 0
        if edge.superlayer == nil {
            layer?.addSublayer(edge)
        }
        edge.place(
            in: bounds, radius: FabricMetric[.bannerRadius], width: appearance.isHighContrast ? 1 : 0,
            colour: FabricColor.resolved(.hairline, in: appearance).color.cgColor)
        glyph.image = FabricSymbol.image(kind.symbol, hierarchicalColour: FabricColor.resolved(kind.glyph, in: appearance).color)
    }
}

/// The local notice band of C47 (Slack's "Only visible to you"): across the full card width on `localNoticeFill`, a
/// 36 pt tile in the avatar column with a 17 pt symbol, "Only visible to you" after an 11 pt `eye`, the sentence in
/// 14 pt Bold, an optional detail, and small outlined buttons 8 pt below, the forward action last. No button has a key
/// equivalent: an inline notice never takes Return from the composer.
package final class LocalNoticeBandView: NSView {
    /// The notice's kind.
    package let kind: LocalNoticeKind
    /// The tile in the avatar column.
    package let tile = NSView()
    /// The tile's symbol.
    package let symbol = NSImageView()
    /// "Only visible to you".
    package let visibility: NSTextField
    /// The `eye` before it.
    package let eye = NSImageView()
    /// The sentence.
    package let sentence: NSTextField
    /// The detail.
    package let detail: NSTextField?
    /// The buttons.
    package let buttons: [ContentButton]
    /// The display options' contrast.
    package let contrast: ContrastSetting
    /// Keeps the buttons' targets alive.
    private var targets: [ClosureButtonTarget] = []

    /// A band of `kind`.
    package init(kind: LocalNoticeKind, visibilityLabel: String = L10n.designOnlyVisibleToYou(), sentence text: String, detail detailText: String?, actions: [StateAction], contrast: ContrastSetting = .standard, appearance: DesignAppearance) {
        self.kind = kind
        self.contrast = contrast
        visibility = stateLabel(visibilityLabel, role: .localNoticeLabel, colour: .fixed(.metaText), appearance: appearance, lines: 1, alignment: .natural)
        sentence = stateLabel(text, role: .localNoticeTitle, colour: .fixed(.bodyText), appearance: appearance, lines: 2, alignment: .natural)
        detail = detailText.map { stateLabel($0, role: .localNoticeDetail, colour: .fixed(.metaText), appearance: appearance, alignment: .natural) }
        var targets: [ClosureButtonTarget] = []
        buttons = actions.map { action in
            let button = ContentButton(title: action.title, style: .smallOutlined)
            let target = ClosureButtonTarget(action.perform)
            targets.append(target)
            button.target = target
            button.action = #selector(ClosureButtonTarget.run(_:))
            button.keyEquivalent = ""
            return button
        }
        self.targets = targets
        super.init(frame: CGRect(x: 0, y: 0, width: 700, height: 100))
        wantsLayer = true
        tile.wantsLayer = true
        symbol.image = FabricSymbol.image(SymbolUse(kind.symbol, 17))
        eye.image = FabricSymbol.image(SymbolUse(.eye, 11))
        for view in [tile, symbol, eye, visibility, sentence] + [detail].compactMap({ $0 }) + buttons {
            addSubview(view)
        }
        symbol.setAccessibilityElement(false)
        eye.setAccessibilityElement(false)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel(visibilityLabel + ", " + text)
        applyColours()
    }

    /// Bands are never decoded from archives.
    package required init?(coder: NSCoder) {
        nil
    }

    /// Top-left coordinates.
    override package var isFlipped: Bool {
        true
    }

    /// Lays the band out on C40's columns: the tile at the message margin, the text column at 68.
    override package func layout() {
        super.layout()
        let margin = FabricMetric[.messageMargin], side = FabricMetric[.localNoticeTile]
        let textX = margin + side + FabricMetric[.avatarToText]
        let width = max(40, bounds.width - textX - margin)
        tile.frame = CGRect(x: margin, y: 8, width: side, height: side)
        symbol.frame = CGRect(x: margin + (side - 20) / 2, y: 8 + (side - 20) / 2, width: 20, height: 20)
        eye.frame = CGRect(x: textX, y: 10, width: 14, height: 12)
        visibility.sizeToFit()
        visibility.frame.origin = CGPoint(x: textX + 16, y: 8)
        var y = 8 + visibility.frame.height + 2
        for label in [sentence] + [detail].compactMap({ $0 }) {
            let size = label.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
            label.frame = CGRect(x: textX, y: y, width: width, height: size.height.rounded(.up))
            y += size.height.rounded(.up) + 2
        }
        y += 6
        var x = textX
        for button in buttons {
            button.frame.origin = CGPoint(x: x, y: y)
            x += button.frame.width + 8
        }
        applyColours()
    }

    /// The band's height for its width.
    package var contentHeight: CGFloat {
        (buttons.last?.frame.maxY ?? detail?.frame.maxY ?? sentence.frame.maxY) + 8
    }

    /// Re-resolves colours.
    override package func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyColours()
    }

    /// The fill, the tile and the Increase Contrast hairlines above and below.
    private func applyColours() {
        let appearance = DesignAppearance(effectiveAppearance, contrast: contrast)
        let card = FabricColor.resolved(.cardBackground, in: appearance)
        layer?.backgroundColor = FabricColor.resolved(.localNoticeFill, in: appearance).over(card).color.cgColor
        tile.layer?.backgroundColor = card.color.cgColor
        tile.layer?.cornerRadius = FabricMetric[.localNoticeTileRadius]
        tile.layer?.cornerCurve = .continuous
        symbol.contentTintColor = FabricColor.resolved(.metaText, in: appearance).color
        eye.contentTintColor = FabricColor.resolved(.metaText, in: appearance).color
        let edge = appearance.isHighContrast ? FabricColor.resolved(.hairline, in: appearance).color.cgColor : nil
        layer?.borderWidth = 0
        edges.forEach { $0.removeFromSuperlayer() }
        edges = []
        if let edge {
            for y in [0, bounds.height - 1] {
                let line = CALayer()
                line.frame = CGRect(x: 0, y: y, width: bounds.width, height: 1)
                line.backgroundColor = edge
                layer?.addSublayer(line)
                edges.append(line)
            }
        }
    }

    /// The Increase Contrast hairlines.
    private var edges: [CALayer] = []
}

/// The two local notices of C47.
nonisolated package enum LocalNoticeKind: Sendable, Hashable, CaseIterable {
    /// An incoming verification request in a conversation.
    case verificationRequest
    /// A member's identity changed.
    case identityChange

    /// The tile's symbol (2.8).
    package var symbol: SymbolName {
        switch self {
        case .verificationRequest: .personBadgeShieldCheckmark
        case .identityChange: .exclamationmarkShield
        }
    }
}

/// The inline error line (2.11 part 1, C69): an outline `exclamationmark.triangle` at 13 pt in `metaText`, 6 pt, one
/// sentence in 13/18 pt `metaText`, then a small outlined Try Again 8 pt after the sentence when both fit, otherwise
/// under it, 6 pt below. Never red (`inlineErrorLineIsNeverRed`).
package final class InlineErrorLineView: NSView {
    /// The triangle.
    package let glyph = NSImageView()
    /// The sentence, ending with a period.
    package let sentence: NSTextField
    /// Try Again, where the failure can be retried.
    package let retry: ContentButton?
    /// Keeps the button's target alive.
    private var target: ClosureButtonTarget?

    /// A line saying `text`, with Try Again when `retry` is given.
    package init(sentence text: String, retry retryAction: StateAction?, appearance: DesignAppearance) {
        sentence = stateLabel(text, role: .prefsDescription, colour: .fixed(.metaText), appearance: appearance, alignment: .natural)
        retry = retryAction.map { ContentButton(title: $0.title, style: .smallOutlined) }
        super.init(frame: CGRect(x: 0, y: 0, width: 400, height: 22))
        if let retry, let retryAction {
            let target = ClosureButtonTarget(retryAction.perform)
            self.target = target
            retry.target = target
            retry.action = #selector(ClosureButtonTarget.run(_:))
            addSubview(retry)
        }
        glyph.image = FabricSymbol.image(SymbolUse(.exclamationmarkTriangle, 13))
        glyph.contentTintColor = FabricColor.resolved(.metaText, in: appearance).color
        glyph.setAccessibilityElement(false)
        addSubview(glyph)
        addSubview(sentence)
    }

    /// Lines are never decoded from archives.
    package required init?(coder: NSCoder) {
        nil
    }

    /// Top-left coordinates.
    override package var isFlipped: Bool {
        true
    }

    /// Whether Try Again sits beside the sentence at the current width.
    package private(set) var retryBesideSentence = true

    /// Lays out the glyph, the sentence and Try Again beside it or under it.
    override package func layout() {
        super.layout()
        glyph.frame = CGRect(x: 0, y: 1, width: 16, height: 16)
        let textX: CGFloat = 16 + 6
        let natural = sentence.attributedStringValue.size().width.rounded(.up) + 4
        let retryWidth = retry.map { $0.frame.width + 8 } ?? 0
        retryBesideSentence = retry == nil || textX + natural + retryWidth <= bounds.width
        let textWidth = retryBesideSentence ? min(natural, bounds.width - textX - retryWidth) : bounds.width - textX
        let size = sentence.sizeThatFits(CGSize(width: max(40, textWidth), height: .greatestFiniteMagnitude))
        sentence.frame = CGRect(x: textX, y: 0, width: max(40, textWidth), height: size.height.rounded(.up))
        if let retry {
            retry.frame.origin = retryBesideSentence
                ? CGPoint(x: sentence.frame.maxX + 8, y: ((sentence.frame.height - retry.frame.height) / 2).rounded())
                : CGPoint(x: textX, y: sentence.frame.maxY + 6)
        }
    }

    /// The line's height after layout.
    package var contentHeight: CGFloat {
        max(sentence.frame.maxY, retry?.frame.maxY ?? 0)
    }
}
