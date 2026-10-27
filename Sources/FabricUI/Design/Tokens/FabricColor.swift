package import AppKit

/// The colour roles of DESIGN.md 2.6, plus the system text colours DESIGN.md 2.2 names in its colour column.
///
/// The raw value is the role's name in the spec table, so the token test reads DESIGN.md and finds each role by it.
/// Treatments that are not colours (`bubblePending`, `editDim`, `historyFaded`) are `OpacityRole`s; the selection and
/// the inspector's background are system materials (`FabricMaterial`); the card footer and card text depend on an
/// image (`FabricColor.cardFooter(edgeMean:)`, `FabricColor.cardText(onFooterLuminance:)`).
nonisolated package enum ColourRole: String, CaseIterable, Sendable {
    /// The transcript's background.
    case transcriptBackground
    /// The sent gradient's top stop.
    case bubbleSentTop
    /// The sent gradient's bottom stop.
    case bubbleSentBottom
    /// The plain (unencrypted) gradient's top stop [D3].
    case bubblePlainTop
    /// The plain gradient's bottom stop.
    case bubblePlainBottom
    /// A received bubble.
    case bubbleReceived
    /// The 1 pt edge of a received bubble under Increase Contrast.
    case bubbleReceivedEdge
    /// Text in a sent bubble.
    case bubbleTextSent
    /// Text in a received bubble.
    case bubbleTextReceived
    /// A link in a sent bubble (underlined).
    case bubbleLinkSent
    /// A link in a received bubble (underlined).
    case bubbleLinkReceived
    /// The darkening over a selected or pressed bubble's own fill.
    case bubbleSelected
    /// Code backgrounds in received bubbles.
    case codeBackgroundReceived
    /// Code backgrounds in sent bubbles.
    case codeBackgroundSent
    /// A reply quote's stroke on one's own message.
    case replyQuoteStrokeOwn
    /// A reply quote's text on one's own message.
    case replyQuoteTextOwn
    /// A reply quote's stroke on another's message.
    case replyQuoteStrokeOther
    /// A reply quote's text on another's message.
    case replyQuoteTextOther
    /// The reply connector.
    case replyLine
    /// Status lines.
    case statusText
    /// Interactive status words ("Edited", "Read by…", "N Replies").
    case statusInteractive
    /// Failures (principle 5).
    case failure
    /// Unread marks.
    case unread
    /// Separators.
    case separator
    /// One's own tapback badges.
    case tapbackOwn
    /// Others' tapback badges.
    case tapbackOther
    /// The heart glyph.
    case tapbackHeart
    /// The reply overlay's and the tapback picker's dim.
    case overlayTint
    /// The overlay under Reduce Transparency.
    case overlayOpaque
    /// The monogram gradient's top stop.
    case monogramTop
    /// The monogram gradient's bottom stop.
    case monogramBottom
    /// The faint disc behind the title chip's and the details header's composites.
    case compositeBackingFaint
    /// The darkened disc behind a selected pin's composite.
    case compositeBackingSelected
    /// File cards (sent files stay grey).
    case fileCard
    /// Poll tint.
    case pollTint
    /// An unvoted poll option's fill.
    case pollUnvotedFill
    /// An unvoted poll option's text: `pollTint`, and `labelColor` under Increase Contrast.
    case pollUnvotedText
    /// A voted poll option's text.
    case pollVotedText
    /// Grouped boxes in the details panel (vibrant).
    case boxFill
    /// A message reached from search or a link, for one second.
    case searchFlash
    /// Skeleton shapes.
    case skeleton
    /// The dim under clear glass over bright video.
    case mediaDim
    /// The call's End button.
    case callEnd
    /// A content card's fill (DESIGN.md C20: `boxFill`-like `quaternarySystemFill`, not vibrant).
    case contentCardFill
    /// `labelColor` (DESIGN.md 2.2's colour column).
    case label
    /// `secondaryLabelColor` (DESIGN.md 2.2's colour column).
    case secondaryLabel
    /// `tertiaryLabelColor` (DESIGN.md 2.2's colour column).
    case tertiaryLabel
    /// `controlAccentColor` (DESIGN.md 2.2's colour column).
    case accent
    /// White, for text on filled marks and monograms (DESIGN.md 2.2's colour column).
    case white

    /// The role's value in each of the four appearances.
    package var definition: ColourDefinition {
        switch self {
        case .transcriptBackground: .same(.appKit(.textBackground))
        case .bubbleSentTop: .same(.chatKit(.blueBalloon0))
        case .bubbleSentBottom: .same(.chatKit(.blueBalloon1))
        case .bubblePlainTop: .same(.chatKit(.greenBalloon0))
        case .bubblePlainBottom: .same(.chatKit(.greenBalloon1))
        case .bubbleReceived:
            ColourDefinition(
                light: .chatKit(.grayBalloonLightMode), dark: .measured(0x3A3A3C), highContrastLight: .chatKit(.grayBalloonLightMode),
                highContrastDark: .measured(0x3A3A3C))
        case .bubbleReceivedEdge: ColourDefinition(standard: .clear, highContrast: .appKit(.separator))
        case .bubbleTextSent: .same(.appKit(.white))
        case .bubbleTextReceived: .same(.appKit(.label))
        case .bubbleLinkSent: .same(.appKit(.white))
        case .bubbleLinkReceived: ColourDefinition(standard: .appKit(.link), highContrast: .appKit(.label))
        case .bubbleSelected: ColourDefinition(standard: .black(0.25), highContrast: .black(0.35))
        case .codeBackgroundReceived: ColourDefinition(standard: .appKit(.quaternarySystemFill), highContrast: .appKit(.tertiarySystemFill))
        case .codeBackgroundSent: ColourDefinition(standard: .white(0.18), highContrast: .white(0.25))
        case .replyQuoteStrokeOwn: .same(.chatKit(.replyBlueBalloon))
        case .replyQuoteTextOwn:
            ColourDefinition(
                light: .chatKit(.replyBlueText), dark: .chatKit(.replyBlueText), highContrastLight: .chatKit(.replyBlueText),
                highContrastDark: .fabric(0x409CFF))
        case .replyQuoteStrokeOther: .same(.chatKit(.replyGrayBalloon))
        case .replyQuoteTextOther: .same(.chatKit(.replyGrayText))
        case .replyLine: .same(.chatKit(.replyLine))
        case .statusText: .same(.appKit(.secondaryLabel))
        case .statusInteractive: .same(.appKit(.controlAccent))
        case .failure: .same(.appKit(.systemRed))
        case .unread: .same(.appKit(.controlAccent))
        case .separator: .same(.appKit(.separator))
        case .tapbackOwn:
            ColourDefinition(
                light: .appKit(.systemBlue), dark: .appKit(.systemBlue), highContrastLight: .chatKit(.blueBalloon1),
                highContrastDark: .chatKit(.blueBalloon1))
        case .tapbackOther: .same(.role(.bubbleReceived))
        case .tapbackHeart:
            ColourDefinition(
                light: .chatKit(.acknowledgmentRed), dark: .chatKit(.acknowledgmentRed), highContrastLight: .fabric(0xD30F45),
                highContrastDark: .appKit(.systemPink))
        case .overlayTint: .same(.chatKit(.inlineReplyTranscriptBackground))
        case .overlayOpaque: .same(.appKit(.windowBackground))
        case .monogramTop:
            ColourDefinition(
                light: .blendTowardWhite(.systemGray, 0.35), dark: .measured(0x6B6779), highContrastLight: .blendTowardWhite(.systemGray, 0.35),
                highContrastDark: .measured(0x6B6779))
        case .monogramBottom:
            ColourDefinition(
                light: .appKit(.systemGray), dark: .measured(0x433B60), highContrastLight: .appKit(.systemGray), highContrastDark: .measured(0x433B60))
        case .compositeBackingFaint: .same(.appKit(.quaternarySystemFill))
        case .compositeBackingSelected: .same(.black(0.32))
        case .fileCard: .same(.role(.bubbleReceived))
        case .pollTint: .same(.appKit(.systemOrange))
        case .pollUnvotedFill: ColourDefinition(standard: .appKitAlpha(.systemOrange, 0.30), highContrast: .appKitAlpha(.systemOrange, 0.45))
        case .pollUnvotedText: ColourDefinition(standard: .appKit(.systemOrange), highContrast: .appKit(.label))
        case .pollVotedText: ColourDefinition(standard: .appKit(.white), highContrast: .appKit(.black))
        case .boxFill: .same(.appKit(.systemFill))
        case .searchFlash:
            ColourDefinition(
                light: .appKitAlpha(.findHighlight, 0.60), dark: .appKitAlpha(.findHighlight, 0.45),
                highContrastLight: .appKitAlpha(.findHighlight, 0.45), highContrastDark: .appKitAlpha(.findHighlight, 0.45))
        case .skeleton: ColourDefinition(standard: .appKit(.quaternarySystemFill), highContrast: .appKit(.tertiarySystemFill))
        case .mediaDim: ColourDefinition(standard: .black(0.35), highContrast: .black(0.50))
        case .callEnd: .same(.appKit(.systemRed))
        case .contentCardFill: .same(.appKit(.quaternarySystemFill))
        case .label: .same(.appKit(.label))
        case .secondaryLabel: .same(.appKit(.secondaryLabel))
        case .tertiaryLabel: .same(.appKit(.tertiaryLabel))
        case .accent: .same(.appKit(.controlAccent))
        case .white: .same(.appKit(.white))
        }
    }
}

/// A role's value in the four appearances of DESIGN.md 2.6.
nonisolated package struct ColourDefinition: Sendable, Hashable {
    /// Aqua.
    package let light: ColourValue
    /// Dark Aqua.
    package let dark: ColourValue
    /// High-contrast Aqua.
    package let highContrastLight: ColourValue
    /// High-contrast Dark Aqua.
    package let highContrastDark: ColourValue

    /// A definition with four values.
    package init(light: ColourValue, dark: ColourValue, highContrastLight: ColourValue, highContrastDark: ColourValue) {
        self.light = light
        self.dark = dark
        self.highContrastLight = highContrastLight
        self.highContrastDark = highContrastDark
    }

    /// A definition with one value in standard contrast and one under Increase Contrast.
    package init(standard: ColourValue, highContrast: ColourValue) {
        self.init(light: standard, dark: standard, highContrastLight: highContrast, highContrastDark: highContrast)
    }

    /// A definition with one value everywhere.
    package static func same(_ value: ColourValue) -> ColourDefinition {
        ColourDefinition(light: value, dark: value, highContrastLight: value, highContrastDark: value)
    }

    /// The value in `appearance`.
    package func value(in appearance: DesignAppearance) -> ColourValue {
        switch appearance {
        case .light: light
        case .dark: dark
        case .highContrastLight: highContrastLight
        case .highContrastDark: highContrastDark
        }
    }
}

/// Where a colour value comes from (DESIGN.md 2.6, D34: the light column holds only system definitions).
nonisolated package indirect enum ColourValue: Sendable, Hashable {
    /// An AppKit system colour.
    case appKit(SystemColour)
    /// An AppKit system colour at an alpha.
    case appKitAlpha(SystemColour, CGFloat)
    /// A ChatKit named colour, its values copied (never loaded from Apple's bundle).
    case chatKit(ChatKitColour)
    /// A value measured from the owner's captures (section 2.12); never in the light column.
    case measured(UInt32)
    /// A value Fabric chooses where ChatKit and AppKit give none that meets the contrast rules; high-contrast columns
    /// only.
    case fabric(UInt32)
    /// White at an alpha.
    case white(CGFloat)
    /// Black at an alpha.
    case black(CGFloat)
    /// Nothing drawn.
    case clear
    /// A system colour blended toward white by a fraction (the light monogram, D35).
    case blendTowardWhite(SystemColour, CGFloat)
    /// The value another role has in the same appearance.
    case role(ColourRole)

    /// Whether the value is a system definition (an AppKit colour, a treatment of one, or a ChatKit colour), as the
    /// light column must be (D34); a measured value is not.
    package var isSystemDefinition: Bool {
        switch self {
        case .appKit, .appKitAlpha, .chatKit, .white, .black, .clear, .blendTowardWhite: true
        case .measured, .fabric: false
        case .role(let role): role.definition.light.isSystemDefinition
        }
    }
}

/// The AppKit colours Fabric's roles name.
nonisolated package enum SystemColour: String, CaseIterable, Sendable {
    /// `textBackgroundColor`.
    case textBackground
    /// `windowBackgroundColor`.
    case windowBackground
    /// `labelColor`.
    case label
    /// `secondaryLabelColor`.
    case secondaryLabel
    /// `tertiaryLabelColor`.
    case tertiaryLabel
    /// `linkColor`.
    case link
    /// `separatorColor`.
    case separator
    /// `controlAccentColor`.
    case controlAccent
    /// `findHighlightColor`.
    case findHighlight
    /// `systemFill`.
    case systemFill
    /// `tertiarySystemFill`.
    case tertiarySystemFill
    /// `quaternarySystemFill`.
    case quaternarySystemFill
    /// `systemRed`.
    case systemRed
    /// `systemOrange`.
    case systemOrange
    /// `systemYellow`.
    case systemYellow
    /// `systemGreen`.
    case systemGreen
    /// `systemTeal`.
    case systemTeal
    /// `systemBlue`.
    case systemBlue
    /// `systemIndigo`.
    case systemIndigo
    /// `systemPurple`.
    case systemPurple
    /// `systemPink`.
    case systemPink
    /// `systemBrown`.
    case systemBrown
    /// `systemGray`.
    case systemGray
    /// `white`.
    case white
    /// `black`.
    case black

    /// The AppKit colour.
    package var color: NSColor {
        switch self {
        case .textBackground: .textBackgroundColor
        case .windowBackground: .windowBackgroundColor
        case .label: .labelColor
        case .secondaryLabel: .secondaryLabelColor
        case .tertiaryLabel: .tertiaryLabelColor
        case .link: .linkColor
        case .separator: .separatorColor
        case .controlAccent: .controlAccentColor
        case .findHighlight: .findHighlightColor
        case .systemFill: .systemFill
        case .tertiarySystemFill: .tertiarySystemFill
        case .quaternarySystemFill: .quaternarySystemFill
        case .systemRed: .systemRed
        case .systemOrange: .systemOrange
        case .systemYellow: .systemYellow
        case .systemGreen: .systemGreen
        case .systemTeal: .systemTeal
        case .systemBlue: .systemBlue
        case .systemIndigo: .systemIndigo
        case .systemPurple: .systemPurple
        case .systemPink: .systemPink
        case .systemBrown: .systemBrown
        case .systemGray: .systemGray
        case .white: .white
        case .black: .black
        }
    }
}

/// The ChatKit named colours DESIGN.md 2.6 copies, with the values ChatKit's public asset catalogue defines for each
/// appearance (read with `assetutil --info`; an appearance the catalogue leaves out falls back as UIKit's trait
/// matching does: high-contrast dark to high-contrast, dark to the default).
nonisolated package enum ChatKitColour: String, CaseIterable, Sendable {
    /// `CKBlueBalloonColor0`.
    case blueBalloon0 = "CKBlueBalloonColor0"
    /// `CKBlueBalloonColor1`.
    case blueBalloon1 = "CKBlueBalloonColor1"
    /// `CKGreenBalloonColor0`.
    case greenBalloon0 = "CKGreenBalloonColor0"
    /// `CKGreenBalloonColor1`.
    case greenBalloon1 = "CKGreenBalloonColor1"
    /// `CKGrayBalloonColorLightMode`.
    case grayBalloonLightMode = "CKGrayBalloonColorLightMode"
    /// `CKReplyBlueBalloonColor`.
    case replyBlueBalloon = "CKReplyBlueBalloonColor"
    /// `CKReplyBlueTextColor`.
    case replyBlueText = "CKReplyBlueTextColor"
    /// `CKReplyGrayBalloonColor`.
    case replyGrayBalloon = "CKReplyGrayBalloonColor"
    /// `CKReplyGrayTextColor`.
    case replyGrayText = "CKReplyGrayTextColor"
    /// `CKReplyLineColor`.
    case replyLine = "CKReplyLineColor"
    /// `CKMessageAcknowledgmentRedColor`.
    case acknowledgmentRed = "CKMessageAcknowledgmentRedColor"
    /// `CKInlineReplyTranscriptBackgroundColor`.
    case inlineReplyTranscriptBackground = "CKInlineReplyTranscriptBackgroundColor"

    /// The value in `appearance`.
    package func value(in appearance: DesignAppearance) -> SRGBValue {
        switch self {
        case .blueBalloon0: appearance.pick(0x5AC8FA, 0x409CFF, 0x0071EB, 0x0069DB)
        case .blueBalloon1: appearance.pick(0x0088FF, 0x0091FF, 0x0040DD, 0x0040DD)
        case .greenBalloon0: appearance.pick(0x53E678, 0x30DB5B, 0x00882D, 0x007D29)
        case .greenBalloon1: appearance.pick(0x34C759, 0x34C759, 0x006923, 0x006923)
        case .grayBalloonLightMode: SRGBValue(hex: 0xE5E5EA)
        case .replyBlueBalloon:
            appearance.pick(
                SRGBValue(red: 0, green: 0.478, blue: 1, alpha: 0.40), SRGBValue(red: 0, green: 0.478, blue: 1, alpha: 0.42),
                SRGBValue(red: 0, green: 0.251, blue: 0.867, alpha: 0.70), SRGBValue(red: 0, green: 0.251, blue: 0.867, alpha: 0.62))
        case .replyBlueText:
            appearance.pick(
                SRGBValue(red: 0, green: 0.478, blue: 1, alpha: 0.80), SRGBValue(red: 0, green: 0.478, blue: 1, alpha: 0.80),
                SRGBValue(red: 0.118, green: 0.431, blue: 0.957, alpha: 1), SRGBValue(red: 0.118, green: 0.431, blue: 0.957, alpha: 1))
        case .replyGrayBalloon:
            appearance.pick(.black(alpha: 0.20), .white(alpha: 0.22), .black(alpha: 0.50), .white(alpha: 0.52))
        case .replyGrayText:
            appearance.pick(.black(alpha: 0.44), .white(alpha: 0.44), .black(alpha: 0.74), .white(alpha: 0.74))
        case .replyLine:
            appearance.pick(.black(alpha: 0.08), .white(alpha: 0.16), .black(alpha: 0.38), .white(alpha: 0.46))
        case .acknowledgmentRed: SRGBValue(hex: 0xFA5E96)
        case .inlineReplyTranscriptBackground:
            appearance.pick(.white(alpha: 0.60), .black(alpha: 0.40), .white(alpha: 0.60), .black(alpha: 0.40))
        }
    }
}

/// One of the four appearances Fabric's own colours resolve in.
nonisolated package enum DesignAppearance: String, CaseIterable, Sendable {
    /// Aqua.
    case light
    /// Dark Aqua.
    case dark
    /// High-contrast Aqua.
    case highContrastLight
    /// High-contrast Dark Aqua.
    case highContrastDark

    /// The appearance `appearance` matches best among the four, made high-contrast when `contrast` is increased.
    ///
    /// The system reports Increase Contrast through the effective appearance (an accessibility appearance); offscreen
    /// there is no such appearance (`NSAppearance(named:)` answers a high-contrast name with the standard appearance),
    /// so Fabric's own drawing also takes `DisplayOptions.contrast`, which the render harness sets for set C of
    /// DESIGN.md 5.3.
    package init(_ appearance: NSAppearance, contrast: ContrastSetting = .standard) {
        let matched = DesignAppearance(bestMatch: appearance.bestMatch(from: DesignAppearance.matchOrder))
        self = contrast == .increased ? matched.highContrast : matched
    }

    /// The appearance named `name`, a result of `bestMatch(from: matchOrder)`; no match is the light appearance.
    package init(bestMatch name: NSAppearance.Name?) {
        switch name {
        case .some(.accessibilityHighContrastDarkAqua): self = .highContrastDark
        case .some(.accessibilityHighContrastAqua): self = .highContrastLight
        case .some(.darkAqua): self = .dark
        default: self = .light
        }
    }

    /// The names `bestMatch` chooses among, high contrast first: it answers with the first name of the list the
    /// appearance descends from, and a high-contrast appearance descends from its standard one too.
    package static let matchOrder: [NSAppearance.Name] = [.accessibilityHighContrastDarkAqua, .accessibilityHighContrastAqua, .darkAqua, .aqua]

    /// The high-contrast form of this appearance.
    package var highContrast: DesignAppearance {
        isDark ? .highContrastDark : .highContrastLight
    }

    /// The AppKit appearance's name.
    package var name: NSAppearance.Name {
        switch self {
        case .light: .aqua
        case .dark: .darkAqua
        case .highContrastLight: .accessibilityHighContrastAqua
        case .highContrastDark: .accessibilityHighContrastDarkAqua
        }
    }

    /// The AppKit appearance.
    package var appearance: NSAppearance {
        NSAppearance(named: name) ?? NSAppearance(named: .aqua) ?? NSAppearance.currentDrawing()
    }

    /// Whether the appearance is dark.
    package var isDark: Bool {
        switch self {
        case .light, .highContrastLight: false
        case .dark, .highContrastDark: true
        }
    }

    /// Whether the appearance is a high-contrast one.
    package var isHighContrast: Bool {
        switch self {
        case .light, .dark: false
        case .highContrastLight, .highContrastDark: true
        }
    }

    /// One of four opaque hex values, by appearance.
    package func pick(_ light: UInt32, _ dark: UInt32, _ highContrastLight: UInt32, _ highContrastDark: UInt32) -> SRGBValue {
        SRGBValue(hex: pickValue(light, dark, highContrastLight, highContrastDark))
    }

    /// One of four values, by appearance.
    package func pick<Value>(_ light: Value, _ dark: Value, _ highContrastLight: Value, _ highContrastDark: Value) -> Value {
        pickValue(light, dark, highContrastLight, highContrastDark)
    }

    /// One of four values, by appearance.
    private func pickValue<Value>(_ light: Value, _ dark: Value, _ highContrastLight: Value, _ highContrastDark: Value) -> Value {
        switch self {
        case .light: light
        case .dark: dark
        case .highContrastLight: highContrastLight
        case .highContrastDark: highContrastDark
        }
    }
}

/// An sRGB colour with alpha, as numbers (resolved roles, ChatKit values, measurements).
nonisolated package struct SRGBValue: Sendable, Hashable {
    /// Red, 0 to 1.
    package let red: CGFloat
    /// Green, 0 to 1.
    package let green: CGFloat
    /// Blue, 0 to 1.
    package let blue: CGFloat
    /// Alpha, 0 to 1.
    package let alpha: CGFloat

    /// A colour from components.
    package init(red: CGFloat, green: CGFloat, blue: CGFloat, alpha: CGFloat = 1) {
        self.red = red
        self.green = green
        self.blue = blue
        self.alpha = alpha
    }

    /// An opaque colour from `0xRRGGBB`.
    package init(hex: UInt32) {
        self.init(
            red: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255)
    }

    /// White at `alpha`.
    package static func white(alpha: CGFloat) -> SRGBValue {
        SRGBValue(red: 1, green: 1, blue: 1, alpha: alpha)
    }

    /// Black at `alpha`.
    package static func black(alpha: CGFloat) -> SRGBValue {
        SRGBValue(red: 0, green: 0, blue: 0, alpha: alpha)
    }

    /// The colour as an `NSColor` in the sRGB space.
    package var color: NSColor {
        NSColor(srgbRed: red, green: green, blue: blue, alpha: alpha)
    }

    /// This colour composited over an opaque `background` (source over).
    package func over(_ background: SRGBValue) -> SRGBValue {
        SRGBValue(
            red: red * alpha + background.red * (1 - alpha), green: green * alpha + background.green * (1 - alpha),
            blue: blue * alpha + background.blue * (1 - alpha), alpha: 1)
    }

    /// This colour mixed toward `other` by `fraction` (0 keeps it, 1 gives `other`), component-wise in sRGB.
    package func mixed(toward other: SRGBValue, by fraction: CGFloat) -> SRGBValue {
        SRGBValue(
            red: red + (other.red - red) * fraction, green: green + (other.green - green) * fraction,
            blue: blue + (other.blue - blue) * fraction, alpha: alpha + (other.alpha - alpha) * fraction)
    }

    /// The WCAG relative luminance of the colour's components (alpha ignored).
    package var relativeLuminance: CGFloat {
        0.2126 * Self.linear(red) + 0.7152 * Self.linear(green) + 0.0722 * Self.linear(blue)
    }

    /// The WCAG contrast ratio between two opaque colours.
    package func contrast(with other: SRGBValue) -> CGFloat {
        let lighter = max(relativeLuminance, other.relativeLuminance)
        let darker = min(relativeLuminance, other.relativeLuminance)
        return (lighter + 0.05) / (darker + 0.05)
    }

    /// The CIE76 colour difference (ΔE) between two opaque colours, through CIELAB with a D65 white.
    package func deltaE(to other: SRGBValue) -> CGFloat {
        let first = lab, second = other.lab
        let dl = first.lightness - second.lightness, da = first.a - second.a, db = first.b - second.b
        return (dl * dl + da * da + db * db).squareRoot()
    }

    /// `0xRRGGBB` of the colour, rounded.
    package var hex: UInt32 {
        (Self.byte(red) << 16) | (Self.byte(green) << 8) | Self.byte(blue)
    }

    /// The colour in CIELAB.
    private var lab: LabValue {
        let r = Self.linear(red), g = Self.linear(green), b = Self.linear(blue)
        let x = (0.4124 * r + 0.3576 * g + 0.1805 * b) / 0.95047
        let y = 0.2126 * r + 0.7152 * g + 0.0722 * b
        let z = (0.0193 * r + 0.1192 * g + 0.9505 * b) / 1.08883
        let fx = Self.labCurve(x), fy = Self.labCurve(y), fz = Self.labCurve(z)
        return LabValue(lightness: 116 * fy - 16, a: 500 * (fx - fy), b: 200 * (fy - fz))
    }

    /// The sRGB transfer function, inverted.
    private static func linear(_ component: CGFloat) -> CGFloat {
        component <= 0.04045 ? component / 12.92 : pow((component + 0.055) / 1.055, 2.4)
    }

    /// The CIELAB companding curve.
    private static func labCurve(_ value: CGFloat) -> CGFloat {
        value > 0.008856 ? pow(value, 1.0 / 3.0) : 7.787 * value + 16.0 / 116.0
    }

    /// A component as a byte, rounded and clamped.
    private static func byte(_ component: CGFloat) -> UInt32 {
        UInt32(max(0, min(255, (component * 255).rounded())))
    }
}

/// A colour in CIELAB, for ΔE.
nonisolated private struct LabValue {
    /// L*.
    let lightness: CGFloat
    /// a*.
    let a: CGFloat
    /// b*.
    let b: CGFloat
}

/// The colour roles as `NSColor`s that resolve in the appearance they draw in (DESIGN.md 2.1, 2.6).
///
/// Each role is an `NSColor(name:dynamicProvider:)` that picks its value with `appearance.bestMatch(from:)` over the
/// four appearances; a system value returns the system colour itself, so it resolves as AppKit resolves it.
///
/// ```swift
/// layer.backgroundColor = FabricColor.color(.bubbleReceived).cgColor   // inside the view's effective appearance
/// let ink = FabricColor.resolved(.bubbleSentTop, in: .dark)            // numbers, for tests and gradients
/// ```
nonisolated package enum FabricColor {
    /// The colour of `role`: the AppKit colour itself when the role is one system colour in every appearance (so
    /// AppKit's own resolution and vibrancy apply, DESIGN.md 2.9), otherwise a dynamic colour.
    package static func color(_ role: ColourRole) -> NSColor {
        let definition = role.definition
        if definition.light == definition.dark, definition.light == definition.highContrastLight,
            definition.light == definition.highContrastDark, case .appKit(let system) = definition.light
        {
            return system.color
        }
        return NSColor(name: NSColor.Name(role.rawValue)) { appearance in
            color(of: role.definition.value(in: DesignAppearance(appearance)), in: DesignAppearance(appearance))
        }
    }

    /// The colour of `role` resolved in `appearance`, as sRGB numbers.
    package static func resolved(_ role: ColourRole, in appearance: DesignAppearance) -> SRGBValue {
        resolved(role.definition.value(in: appearance), in: appearance)
    }

    /// `value` resolved in `appearance`, as sRGB numbers.
    package static func resolved(_ value: ColourValue, in appearance: DesignAppearance) -> SRGBValue {
        switch value {
        case .chatKit(let named): return named.value(in: appearance)
        case .measured(let hex), .fabric(let hex): return SRGBValue(hex: hex)
        case .white(let alpha): return .white(alpha: alpha)
        case .black(let alpha): return .black(alpha: alpha)
        case .clear: return SRGBValue(red: 0, green: 0, blue: 0, alpha: 0)
        case .role(let role): return resolved(role, in: appearance)
        case .appKit, .appKitAlpha, .blendTowardWhite:
            return components(of: color(of: value, in: appearance), in: appearance)
        }
    }

    /// The sRGB numbers of an AppKit colour drawn in `appearance`.
    package static func components(of color: NSColor, in appearance: DesignAppearance) -> SRGBValue {
        var value = SRGBValue(red: 0, green: 0, blue: 0, alpha: 0)
        appearance.appearance.performAsCurrentDrawingAppearance {
            guard let srgb = color.usingColorSpace(.sRGB) else {
                return
            }
            value = SRGBValue(red: srgb.redComponent, green: srgb.greenComponent, blue: srgb.blueComponent, alpha: srgb.alphaComponent)
        }
        return value
    }

    /// The palette of room monograms (D23): eight system hues, each a flat fill.
    package static let roomMonogramPalette: [SystemColour] = [
        .systemBlue, .systemPurple, .systemPink, .systemOrange, .systemGreen, .systemTeal, .systemIndigo, .systemBrown,
    ]

    /// A link or file card's footer (DESIGN.md 2.6 `cardFooter`): the mean colour of the preview image's bottom row of
    /// 4 px times 0.92, or `bubbleReceived` without an image.
    package static func cardFooter(edgeMean: SRGBValue?) -> NSColor {
        guard let edgeMean else {
            return color(.bubbleReceived)
        }
        return SRGBValue(
            red: edgeMean.red * cardFooterFactor, green: edgeMean.green * cardFooterFactor, blue: edgeMean.blue * cardFooterFactor
        ).color
    }

    /// The factor the image's edge is darkened by in a card footer.
    package static let cardFooterFactor: CGFloat = 0.92

    /// The appearance a card's text resolves in over a footer of `luminance`: Aqua at 0.5 or more, else Dark Aqua
    /// (DESIGN.md 2.6 `cardText`).
    package static func cardText(onFooterLuminance luminance: CGFloat) -> DesignAppearance {
        luminance >= 0.5 ? .light : .dark
    }

    /// The AppKit colour of `value` in `appearance`.
    private static func color(of value: ColourValue, in appearance: DesignAppearance) -> NSColor {
        switch value {
        case .appKit(let system): return system.color
        case .appKitAlpha(let system, let alpha):
            // withAlphaComponent resolves a system colour in the current appearance, so it is taken inside the one asked.
            var tinted = system.color
            appearance.appearance.performAsCurrentDrawingAppearance {
                tinted = system.color.usingColorSpace(.sRGB)?.withAlphaComponent(alpha) ?? system.color.withAlphaComponent(alpha)
            }
            return tinted
        case .blendTowardWhite(let system, let fraction):
            var blended = system.color
            appearance.appearance.performAsCurrentDrawingAppearance {
                blended = system.color.usingColorSpace(.sRGB)?.blended(withFraction: fraction, of: .white) ?? system.color
            }
            return blended
        case .role(let role): return color(of: role.definition.value(in: appearance), in: appearance)
        case .chatKit, .measured, .fabric, .white, .black, .clear: return resolved(value, in: appearance).color
        }
    }
}

/// Treatments that change a view's opacity instead of its colour (DESIGN.md 2.6).
nonisolated package enum OpacityRole: String, CaseIterable, Sendable {
    /// A bubble waiting for more than 2 s [S12].
    case bubblePending
    /// Other bubbles while editing in place.
    case editDim
    /// Earlier versions in the inline edit history.
    case historyFaded

    /// The opacity in standard contrast and under Increase Contrast.
    package func opacity(_ contrast: ContrastLevel) -> CGFloat {
        switch (self, contrast) {
        case (.bubblePending, .standard): 0.6
        case (.bubblePending, .high): 0.8
        case (.editDim, .standard), (.historyFaded, .standard): 0.5
        case (.editDim, .high), (.historyFaded, .high): 0.7
        }
    }
}

/// Standard or high contrast, the two columns pairs of DESIGN.md 2.6 differ by.
nonisolated package enum ContrastLevel: Sendable, Hashable, CaseIterable {
    /// Standard contrast.
    case standard
    /// Increase Contrast.
    case high

    /// The level an appearance belongs to.
    package init(_ appearance: DesignAppearance) {
        self = appearance.isHighContrast ? .high : .standard
    }
}

/// The system materials Fabric's roles name instead of colours (DESIGN.md 2.6 `selection`, `panelBackground`).
nonisolated package enum FabricMaterial: Sendable, Hashable, CaseIterable {
    /// The source list's own selection: an emphasised `.selection` material (the pinned tile uses it too).
    case selection
    /// The inspector's system material.
    case panelBackground

    /// The AppKit material.
    package var material: NSVisualEffectView.Material {
        switch self {
        case .selection: .selection
        case .panelBackground: .sidebar
        }
    }
}
