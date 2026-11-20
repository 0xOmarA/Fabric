package import AppKit
internal import FabricStrings

/// A banner's kind (DESIGN.md C37): there is no red banner.
nonisolated package enum BannerKind: Sendable, Hashable, CaseIterable {
    /// A condition that stops or limits the account.
    case warning
    /// An announcement.
    case info

    /// The glyph (2.8: 20 pt, every layer in the kind's glyph role): monochrome, so the triangle and the circle draw
    /// at the role's full strength with the mark cut out of them and meet 2.6.10's 3:1 on the fill; hierarchical
    /// rendering would draw the body at a fraction of the role, about 1.5:1.
    package var symbol: SymbolUse {
        switch self {
        case .warning: SymbolUse(.exclamationmarkTriangleFill, 20)
        case .info: SymbolUse(.infoCircleFill, 20)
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

/// Whether a banner card speaks when it is shown (C37, 3.20.7): the conversation card's status banner announces its
/// title once at high priority; the same view as a Settings pane's banner row stays silent, since the pane's own
/// content says what the row does.
@MainActor
package enum BannerAnnouncement {
    /// Never announced.
    case silent
    /// Announced through `poster` the first time the card is in a window, and never again for this card.
    case onceWhenShown(any AccessibilityPosting)
}

/// Whether a banner's one announcement has been made.
private enum BannerAnnouncementState {
    /// Not yet.
    case pending
    /// Made, or never to be made.
    case done
}

/// The tier-3 banner card of C37: a 12 pt continuous-corner rectangle in the kind's fill, the glyph at 20 pt, the
/// title in 13 pt Bold `bodyText`, the body in 13/18 pt `bodyText`, an optional quote in 12.5/17 pt `metaText`, Slack's
/// outlined buttons trailing (`ContentButton` `.outlined`: 28 pt, radius 6, a 1 pt `controlEdge` on `cardBackground`,
/// the title in 13 pt Lato Bold, as Slack draws its banners' actions; never glass, no key equivalent, so a banner never
/// takes Return from the composer), and an optional close button. Below 560 pt of width the buttons move to a row
/// under the text.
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
    package let buttons: [ContentButton]
    /// The close button, where 3.20 makes the banner dismissible.
    package let closeButton: ContentButton?
    /// The display options' contrast (a 1 pt `hairline` edge under Increase Contrast).
    package let contrast: ContrastSetting
    /// Keeps the buttons' targets alive.
    private var targets: [ClosureButtonTarget] = []
    /// The Increase Contrast `hairline` edge, drawn inside the card's outline.
    private let edge = InsideEdgeLayer()
    /// Where the glyph's ink lies in its image (y up), so the glyph is placed by what it draws: the image is wider and
    /// taller than its ink by the symbol's own padding.
    private let glyphInk: CGRect?
    /// Whether and through what the card announces itself.
    private let announcement: BannerAnnouncement
    /// Whether the card's one announcement is still to come.
    private var announcementState: BannerAnnouncementState

    /// A banner of `kind`; `announcement` says whether it speaks its title when first shown.
    package init(
        kind: BannerKind, text: BannerText, actions: [StateAction], close: StateAction?, contrast: ContrastSetting = .standard, appearance: DesignAppearance,
        announcement: BannerAnnouncement = .silent
    ) {
        self.kind = kind
        self.contrast = contrast
        self.announcement = announcement
        switch announcement {
        case .silent: announcementState = .done
        case .onceWhenShown: announcementState = .pending
        }
        let appearance = DesignAppearance(appearance.appearance, contrast: contrast)
        titleLabel = stateLabel(text.title, role: .bannerTitle, colour: .fixed(.bodyText), appearance: appearance, lines: 2, alignment: .natural)
        bodyLabel = stateLabel(text.body, role: .bannerBody, colour: .fixed(.bodyText), appearance: appearance, lines: 3, alignment: .natural)
        quoteLabel = text.quote.map { stateLabel($0, role: .bannerQuote, colour: .fixed(.metaText), appearance: appearance, lines: 2, alignment: .natural) }
        var targets: [ClosureButtonTarget] = []
        buttons = actions.map { action in
            let button = ContentButton(title: action.title, style: action.isDestructive ? .destructive : .outlined, font: Self.buttonFont)
            button.contrast = contrast
            let target = ClosureButtonTarget(action.perform)
            targets.append(target)
            button.target = target
            button.action = #selector(ClosureButtonTarget.run(_:))
            return button
        }
        closeButton = close.map { action in
            let button = ContentButton(symbol: SymbolUse(.xmark, 11), label: action.title, ink: .metaText)
            button.contrast = contrast
            let target = ClosureButtonTarget(action.perform)
            targets.append(target)
            button.target = target
            button.action = #selector(ClosureButtonTarget.run(_:))
            return button
        }
        self.targets = targets
        let image = FabricSymbol.image(kind.symbol)
        glyphInk = image.flatMap(SymbolInk.bounds(of:))
        super.init(frame: CGRect(x: 0, y: 0, width: 640, height: 80))
        wantsLayer = true
        glyph.image = image
        glyph.imageScaling = .scaleNone
        glyph.hideFromVoiceOver()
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

    /// Announces the title at high priority the first time the card goes into a window (3.20.7: once per fact; the
    /// host makes one card per fact). Moving between windows, re-laying out and appearance changes say nothing more.
    override package func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        guard newWindow != nil, case .pending = announcementState, case .onceWhenShown(let poster) = announcement else {
            return
        }
        announcementState = .done
        poster.announce(titleLabel.stringValue, priority: .high, from: self)
    }

    /// A banner button's title: 13 pt Lato Bold, as Slack's banner actions.
    package static var buttonFont: NSFont {
        FabricFont.font(size: 13, weight: .bold, design: .standard)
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
    /// then the text column; buttons trailing beside the text, or under it when narrow. The glyph draws at its own
    /// size, never scaled into a box, its ink centred in the 20 pt column with its top on the title's cap height.
    override package func layout() {
        super.layout()
        let leading: CGFloat = 14, trailing: CGFloat = closeButton == nil ? 12 : 36, top: CGFloat = 12
        let glyphSide = MetricToken.banner.numbers.last ?? 20
        let textX = leading + glyphSide + 12
        let buttonsWidth = buttons.map(\.frame.width).reduce(0, +) + CGFloat(max(0, buttons.count - 1)) * 8
        let besideText = !buttonsUnderText && !buttons.isEmpty
        let textWidth = max(40, bounds.width - textX - trailing - (besideText ? buttonsWidth + 12 : 0))
        var y = top
        for label in [titleLabel, bodyLabel] + [quoteLabel].compactMap({ $0 }) {
            // An empty line takes no height and no gap: a banner with no body ends at its title (C37's 10 pt to its
            // button), not a blank line lower.
            guard !label.attributedStringValue.string.isEmpty || label === titleLabel else {
                label.frame = CGRect(x: textX, y: y, width: textWidth, height: 0)
                continue
            }
            let size = label.sizeThatFits(CGSize(width: textWidth, height: .greatestFiniteMagnitude))
            label.frame = CGRect(x: textX, y: y, width: textWidth, height: size.height.rounded(.up))
            y += size.height.rounded(.up) + 2
        }
        let textBottom = y - 2
        let imageSize = glyph.image?.size ?? CGSize(width: glyphSide, height: glyphSide)
        let ink = glyphInk ?? CGRect(origin: .zero, size: imageSize)
        let capTop = titleLabel.frame.minY + titleLabel.firstBaselineOffsetFromTop - FabricFont.font(.bannerTitle).capHeight
        glyph.frame = CGRect(
            x: leading + (glyphSide - ink.width) / 2 - ink.minX, y: capTop - (imageSize.height - ink.maxY),
            width: imageSize.width, height: imageSize.height)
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
        glyph.contentTintColor = FabricColor.resolved(kind.glyph, in: appearance).color
        recolour(titleLabel, .fixed(.bodyText), in: appearance)
        recolour(bodyLabel, .fixed(.bodyText), in: appearance)
        if let quoteLabel {
            recolour(quoteLabel, .fixed(.metaText), in: appearance)
        }
    }
}

/// Sets `label`'s text to `role`'s dynamic colour at `appearance`'s contrast over its whole length, keeping its fonts and
/// paragraph: a card made before it reaches its window (a hosted Preferences banner, a live appearance change) takes
/// the appearance it draws in, not the one it was made with.
@MainActor
func recolour(_ label: NSTextField, _ role: PaintRole, in appearance: DesignAppearance) {
    let text = NSMutableAttributedString(attributedString: label.attributedStringValue)
    text.addAttribute(.foregroundColor, value: FabricColor.color(role, contrast: ContrastSetting(appearance)), range: NSRange(location: 0, length: text.length))
    label.attributedStringValue = text
}

/// The local notice band of C47 (Slack's "Only visible to you"): across the full card width on `localNoticeFill`, a
/// 36 pt tile in the avatar column with a 17 pt symbol, the notice's label (3.14.6's "Only visible to you" after an
/// 11 pt `eye`, or 3.14.7's "Verification request · 9:41 AM" with no eye), the sentence in 14 pt Bold, an optional
/// detail, and small outlined buttons 8 pt below, the forward action last. No button has a key equivalent: an inline
/// notice never takes Return from the composer.
package final class LocalNoticeBandView: NSView {
    /// The notice's kind.
    package let kind: LocalNoticeKind
    /// The tile in the avatar column.
    package let tile = NSView()
    /// The tile's symbol.
    package let symbol = NSImageView()
    /// The label line: "Only visible to you", or the request's "Verification request · 9:41 AM".
    package let visibility: NSTextField
    /// The `eye` before "Only visible to you"; absent on a verification request, which the other person also sees.
    package let eye: NSImageView?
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

    /// A band showing `notice`.
    package init(notice: LocalNotice, sentence text: String, detail detailText: String?, actions: [StateAction], contrast: ContrastSetting = .standard, appearance: DesignAppearance) {
        kind = notice.kind
        self.contrast = contrast
        let visibilityLabel = notice.label
        visibility = stateLabel(visibilityLabel, role: .localNoticeLabel, colour: .fixed(.metaText), appearance: appearance, lines: 1, alignment: .natural)
        if case .verificationRequest = notice {
            visibility.font = FabricFont.font(size: FabricFont.font(.localNoticeLabel).pointSize, weight: .regular, design: .monospacedDigits)
            let tabular = NSMutableAttributedString(attributedString: visibility.attributedStringValue)
            tabular.addAttribute(.font, value: visibility.font ?? FabricFont.font(.localNoticeLabel), range: NSRange(location: 0, length: tabular.length))
            visibility.attributedStringValue = tabular
        }
        eye = notice.showsEye ? NSImageView() : nil
        sentence = stateLabel(text, role: .localNoticeTitle, colour: .fixed(.bodyText), appearance: appearance, lines: 2, alignment: .natural)
        detail = detailText.map { stateLabel($0, role: .localNoticeDetail, colour: .fixed(.metaText), appearance: appearance, alignment: .natural) }
        var targets: [ClosureButtonTarget] = []
        buttons = actions.map { action in
            let button = ContentButton(title: action.title, style: .smallOutlined)
            button.contrast = contrast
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
        eye?.image = FabricSymbol.image(SymbolUse(.eye, 11))
        let leading: [NSView] = [tile, symbol] + [eye].compactMap { $0 }
        let lines: [NSView] = [visibility, sentence] + [detail].compactMap { $0 }
        for view in leading + lines + buttons {
            addSubview(view)
        }
        symbol.hideFromVoiceOver()
        eye?.hideFromVoiceOver()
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
        eye?.frame = CGRect(x: textX, y: 10, width: 14, height: 12)
        visibility.sizeToFit()
        visibility.frame.origin = CGPoint(x: eye == nil ? textX : textX + 16, y: 8)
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
        eye?.contentTintColor = FabricColor.resolved(.metaText, in: appearance).color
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

/// What a C47 band notices, with what its label line needs.
nonisolated package enum LocalNotice: Sendable, Hashable {
    /// A member's identity changed (3.14.6): Fabric computes this notice and no one else sees it, so the label is
    /// "Only visible to you" after the `eye`.
    case identityChange
    /// An incoming verification request (3.14.7), at `time`, the request's time as the transcript writes it ("9:41
    /// AM"): the request is the other person's own message, so the label names it and its time and never claims it
    /// is private.
    case verificationRequest(time: String)

    /// The notice's kind.
    package var kind: LocalNoticeKind {
        switch self {
        case .identityChange: .identityChange
        case .verificationRequest: .verificationRequest
        }
    }

    /// The label line's words.
    package var label: String {
        switch self {
        case .identityChange: L10n.designOnlyVisibleToYou()
        case .verificationRequest(let time): L10n.designVerificationRequestLabel(time: time)
        }
    }

    /// Whether the `eye` comes before the label: only a notice that really is private shows it.
    package var showsEye: Bool {
        switch self {
        case .identityChange: true
        case .verificationRequest: false
        }
    }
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

/// The inline error line (2.11 part 1, C69): Slack's 12 × 10 pt outline triangle (`RefusalTriangle`, the sign-in pages'
/// field error mark) in `metaText` standing on the sentence's baseline, its ink 3.5 pt before the sentence's as on
/// Slack's field error line (`states/030`), one sentence in 13/18 pt `metaText`, then a small outlined Try Again 8 pt
/// after the sentence when both fit, otherwise under it, 6 pt below. Never red (`inlineErrorLineIsNeverRed`).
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
            retry.contrast = ContrastSetting(appearance)
            let target = ClosureButtonTarget(retryAction.perform)
            self.target = target
            retry.target = target
            retry.action = #selector(ClosureButtonTarget.run(_:))
            addSubview(retry)
        }
        glyph.image = RefusalTriangle.image()
        glyph.imageScaling = .scaleNone
        glyph.contentTintColor = FabricColor.color(.fixed(.metaText), contrast: ContrastSetting(appearance))
        glyph.hideFromVoiceOver()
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
    /// The space between the triangle's ink and the sentence's: Slack's 17 pt to the text less the mark's 1.5 pt start
    /// and 12 pt width.
    static let markGap: CGFloat = 3.5
    /// Where a label's text starts inside its frame: the cell's inset and the line fragment padding.
    static let textInset: CGFloat = 2

    /// Lays out the glyph, the sentence and Try Again beside it or under it.
    override package func layout() {
        super.layout()
        let mark = RefusalTriangle.size
        let textX = mark.width + Self.markGap - Self.textInset
        let natural = sentence.attributedStringValue.size().width.rounded(.up) + 4
        let retryWidth = retry.map { $0.frame.width + 8 } ?? 0
        retryBesideSentence = retry == nil || textX + natural + retryWidth <= bounds.width
        let textWidth = retryBesideSentence ? min(natural, bounds.width - textX - retryWidth) : bounds.width - textX
        let size = sentence.sizeThatFits(CGSize(width: max(40, textWidth), height: .greatestFiniteMagnitude))
        sentence.frame = CGRect(x: textX, y: 0, width: max(40, textWidth), height: size.height.rounded(.up))
        if let retry {
            if retryBesideSentence {
                let sentenceBaseline = sentence.firstBaselineOffsetFromTop
                let retryBaseline = retry.contentTitleBaselineFromTop
                let baseline = max(sentenceBaseline, retryBaseline)
                sentence.frame.origin.y = baseline - sentenceBaseline
                retry.frame.origin = CGPoint(x: sentence.frame.maxX + 8, y: baseline - retryBaseline)
            } else {
                retry.frame.origin = CGPoint(x: textX, y: sentence.frame.maxY + 6)
            }
        }
        let baseline = sentence.frame.minY + sentence.firstBaselineOffsetFromTop
        glyph.frame = CGRect(origin: CGPoint(x: 0, y: (baseline - mark.height).rounded()), size: mark)
    }

    /// The line's height after layout.
    package var contentHeight: CGFloat {
        max(sentence.frame.maxY, retry?.frame.maxY ?? 0)
    }
}
