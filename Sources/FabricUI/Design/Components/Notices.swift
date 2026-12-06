package import AppKit
package import FabricComponents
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
        case .warning: SymbolUse(.exclamationmarkTriangleFill, NoticeCardView.glyphSize)
        case .info: SymbolUse(.infoCircleFill, NoticeCardView.glyphSize)
        }
    }

    /// The fill; Preferences' warning is Slack's quieter one.
    package func fill(settings: Bool = false) -> ColourRole {
        switch self {
        case .warning: settings ? .prefsBannerWarningFill : .bannerWarningFill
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
    /// A plain contact the reader can select.
    package let administrator: String?
    /// The number of other active notices, when present.
    package let additionalNotices: String?

    /// A banner's text.
    package init(title: String, body: String, quote: String? = nil, administrator: String? = nil, additionalNotices: String? = nil) {
        self.title = title
        self.body = body
        self.quote = quote
        self.administrator = administrator
        self.additionalNotices = additionalNotices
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

/// Supplies C37 with the host's banner roles, controls and optional one-time announcement.
package final class BannerCardView: NoticeCardView {
    /// Whether this is a warning or informational card.
    package let kind: BannerKind
    /// The shared primary and secondary buttons.
    package let buttons: [ContentButton]
    /// The optional close control.
    package let closeButton: ContentButton?
    /// The configured contrast preference.
    package let contrast: ContrastSetting

    /// A resolved account or Settings notice. The kit owns the measured card and binds its actions. A `settings` card
    /// sets its title in Preferences' larger regular type, as Slack's Preferences banners.
    package init(
        kind: BannerKind, text: BannerText, actions: [StateAction], close: StateAction?, contrast: ContrastSetting = .standard, appearance: DesignAppearance,
        announcement: BannerAnnouncement = .silent, settings: Bool = false
    ) {
        self.kind = kind
        self.contrast = contrast
        let appearance = DesignAppearance(appearance.appearance, contrast: contrast)
        let buttons = actions.map { action in
            let button = ContentButton(title: action.title, style: action.isDestructive ? .destructive : .outlined, font: Self.buttonFont)
            button.contrast = contrast
            return button
        }
        self.buttons = buttons
        let closeButton = close.map { action in
            let button = ContentButton(symbol: SymbolUse(.xmark, Self.closeGlyphSize), label: action.title, ink: .metaText)
            button.contrast = contrast
            return button
        }
        self.closeButton = closeButton
        let dismiss: (NSButton, () -> Void)? = close.flatMap { action in closeButton.map { ($0, action.perform) } }
        let announce: ((String, NSView) -> Void)?
        switch announcement {
        case .silent: announce = nil
        case .onceWhenShown(let poster): announce = { poster.announce($0, priority: .high, from: $1) }
        }
        let image = FabricSymbol.image(kind.symbol)
        let edge = InsideEdgeLayer()
        super.init(
            title: stateText(
                text.title, role: settings ? .prefsBannerText : .bannerTitle, colour: .fixed(settings ? .listButtonText : .bodyText), appearance: appearance,
                alignment: .natural),
            body: stateText(text.body, role: .bannerBody, colour: .fixed(.bodyText), appearance: appearance, alignment: .natural),
            quote: text.quote.map { stateText($0, role: .bannerQuote, colour: .fixed(.metaText), appearance: appearance, alignment: .natural) },
            administrator: text.administrator.map { stateText($0, role: .bannerQuote, colour: .fixed(.metaText), appearance: appearance, alignment: .natural) },
            additionalNotices: text.additionalNotices.map { stateText($0, role: .bannerQuote, colour: .fixed(.metaText), appearance: appearance, alignment: .natural) },
            image: image, glyphInk: image.flatMap(SymbolInk.bounds(of:)), titleCapHeight: FabricFont.font(settings ? .prefsBannerText : .bannerTitle).capHeight,
            actions: zip(buttons, actions).map { ($0.0, $0.1.perform) },
            close: dismiss,
            look: { native in
                let appearance = DesignAppearance(native, contrast: contrast)
                let card = FabricColor.resolved(.cardBackground, in: appearance)
                return NoticeCardLook(
                    fill: FabricColor.resolved(kind.fill(settings: settings), in: appearance).over(card).color,
                    symbol: FabricColor.resolved(kind.glyph, in: appearance).color,
                    text: FabricColor.color(.fixed(settings ? .listButtonText : .bodyText), contrast: ContrastSetting(appearance)),
                    quote: FabricColor.color(.fixed(.metaText), contrast: ContrastSetting(appearance)),
                    edge: appearance.isHighContrast ? FabricColor.resolved(.hairline, in: appearance).color : nil)
            }, edgeLayer: edge,
            placeEdge: { bounds, radius, ink in
                edge.place(in: bounds, radius: radius, width: ink == nil ? 0 : 1, colour: ink?.cgColor)
            }, announce: announce)
    }

    /// The displayed title, used by hosts that address a specific account notice.
    package var titleLabel: NSTextField { headingLabel }

    /// The height contract shared by the account status slot and the Settings representable.
    package func height(forWidth width: CGFloat) -> CGFloat {
        fittedHeight(forWidth: width)
    }

    /// A banner button's C37 title.
    package static var buttonFont: NSFont {
        FabricFont.font(.bannerTitle)
    }

    /// The close symbol's measured point size.
    private static let closeGlyphSize: CGFloat = 11

    /// This adapter requires a resolved account or Settings card.
    package required init?(coder: NSCoder) {
        nil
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
package final class LocalNoticeBandView: LocalNoticeBand {
    /// The application's notice kind.
    package let kind: LocalNoticeKind
    /// Keeps the native targets alive while the notice is shown.
    private var targets: [ClosureButtonTarget] = []

    /// Resolves the notice's wording, imagery and available actions for the kit.
    package init(notice: LocalNotice, sentence text: String, detail detailText: String?, actions: [StateAction], contrast: ContrastSetting = .standard, appearance: DesignAppearance) {
        kind = notice.kind
        let visibilityLabel = notice.label
        let visibility = stateLabel(visibilityLabel, role: .localNoticeLabel, colour: .fixed(.metaText), appearance: appearance, lines: 1, alignment: .natural)
        if case .verificationRequest = notice {
            let font = FabricFont.font(size: FabricFont.font(.localNoticeLabel).pointSize, weight: .regular, design: .monospacedDigits)
            LocalNoticeBand.applyTabularFont(font, to: visibility)
        }
        let sentence = stateLabel(text, role: .localNoticeTitle, colour: .fixed(.bodyText), appearance: appearance, lines: 2, alignment: .natural)
        let detail = detailText.map { stateLabel($0, role: .localNoticeDetail, colour: .fixed(.metaText), appearance: appearance, alignment: .natural) }
        var targets: [ClosureButtonTarget] = []
        let buttons = actions.map { action in
            let button = ContentButton(title: action.title, style: .smallOutlined)
            button.contrast = contrast
            let target = ClosureButtonTarget(action.perform)
            targets.append(target)
            button.target = target
            button.action = #selector(ClosureButtonTarget.run(_:))
            return button
        }
        self.targets = targets
        super.init(
            visibility: visibility, sentence: sentence, detail: detail, buttons: buttons,
            symbol: FabricSymbol.image(SymbolUse(kind.symbol, LocalNoticeBand.symbolSize)),
            eye: notice.showsEye ? FabricSymbol.image(SymbolUse(.eye, LocalNoticeBand.eyeSize)) : nil,
            margin: FabricMetric[.messageMargin], avatarGap: FabricMetric[.avatarToText], look: { native in
                let appearance = DesignAppearance(native, contrast: contrast)
                let card = FabricColor.resolved(.cardBackground, in: appearance)
                return LocalNoticeBand.Look(
                    fill: FabricColor.resolved(.localNoticeFill, in: appearance).over(card).color, tile: card.color,
                    glyph: FabricColor.resolved(.metaText, in: appearance).color,
                    edge: appearance.isHighContrast ? FabricColor.resolved(.hairline, in: appearance).color : nil)
            })
    }

    /// Bands need the resolved notice and current palette.
    package required init?(coder: NSCoder) { nil }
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

/// Supplies the C69 retry notice with the app's native button, text styling and current contrast.
@MainActor
package func makeInlineRetryNotice(
    sentence text: String, retry: StateAction?, appearance: DesignAppearance, showsMarker: Bool = true, ink: PaintRole = .fixed(.metaText)
) -> InlineNoticeView {
    let sentence = stateLabel(text, role: .prefsDescription, colour: ink, appearance: appearance, alignment: .natural)
    let contrast = ContrastSetting(appearance)
    let button = retry.map { action in
        let button = ContentButton(title: action.title, style: .smallOutlined)
        button.contrast = contrast
        return button
    }
    return InlineNoticeView(
        sentence: sentence, tint: FabricColor.color(ink, contrast: contrast), placement: .retry,
        actions: button.map { [$0] } ?? [], showsMarker: showsMarker, retryAction: retry?.perform)
}
