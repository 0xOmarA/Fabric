package import AppKit

/// A role's four values (DESIGN.md 2.6.1): light, dark, light Increase Contrast and dark Increase Contrast; nil where
/// the table says "none", so the role draws nothing there.
nonisolated package struct ColourDefinition: Sendable, Hashable {
    /// Aqua.
    package let light: ColourValue?
    /// Dark Aqua.
    package let dark: ColourValue?
    /// High-contrast Aqua.
    package let highContrastLight: ColourValue?
    /// High-contrast Dark Aqua.
    package let highContrastDark: ColourValue?

    /// The four values in the tables' column order.
    package init(_ light: ColourValue?, _ dark: ColourValue?, _ highContrastLight: ColourValue?, _ highContrastDark: ColourValue?) {
        self.light = light
        self.dark = dark
        self.highContrastLight = highContrastLight
        self.highContrastDark = highContrastDark
    }

    /// The value in `appearance`.
    package func value(in appearance: DesignAppearance) -> ColourValue? {
        appearance.pick(light, dark, highContrastLight, highContrastDark)
    }

    /// The four values in column order.
    package var values: [ColourValue?] {
        [light, dark, highContrastLight, highContrastDark]
    }
}

/// Where one of a role's values comes from.
nonisolated package enum ColourValue: Sendable, Hashable {
    /// A custom sRGB value with its alpha, written in the table ("#1D1A20", "white 3.5%").
    case srgb(SRGBValue)
    /// An AppKit system colour itself, so the system resolves it (a [Sys] role).
    case system(SystemColour)
    /// Another role's value in the same appearance (an edge "in `hairline`").
    case role(ColourRole)
    /// The system accent at an alpha (`selectedCardTint`, "`accent` 7%").
    case accent(alpha: CGFloat)

    /// An opaque or translucent value from `0xRRGGBB`.
    package static func hex(_ hex: UInt32, alpha: CGFloat = 1) -> ColourValue {
        .srgb(SRGBValue(hex: hex, alpha: alpha))
    }

    /// White at an alpha.
    package static func white(_ alpha: CGFloat) -> ColourValue {
        .srgb(.white(alpha: alpha))
    }

    /// Black at an alpha.
    package static func black(_ alpha: CGFloat) -> ColourValue {
        .srgb(.black(alpha: alpha))
    }
}

/// The AppKit colours DESIGN.md 2.6 names as [Sys] roles, and those `LegacyStyle` keeps for surfaces not redrawn yet.
nonisolated package enum SystemColour: String, CaseIterable, Sendable {
    /// `labelColor`.
    case label
    /// `secondaryLabelColor`.
    case secondaryLabel
    /// `tertiaryLabelColor`.
    case tertiaryLabel
    /// `quaternaryLabelColor`.
    case quaternaryLabel
    /// `separatorColor`.
    case separator
    /// `controlAccentColor`.
    case controlAccent
    /// `selectedContentBackgroundColor`.
    case selectedContentBackground
    /// `unemphasizedSelectedContentBackgroundColor`.
    case unemphasizedSelectedContentBackground
    /// `selectedTextBackgroundColor`.
    case selectedTextBackground
    /// `alternateSelectedControlTextColor`.
    case alternateSelectedControlText
    /// `tertiarySystemFill`.
    case tertiarySystemFill
    /// `quaternarySystemFill`.
    case quaternarySystemFill
    /// `windowBackgroundColor`.
    case windowBackground
    /// `systemRed`.
    case systemRed
    /// `systemOrange`.
    case systemOrange
    /// `systemGreen`.
    case systemGreen
    /// `systemBlue`.
    case systemBlue
    /// `systemIndigo`.
    case systemIndigo
    /// `black`.
    case black

    /// The AppKit colour.
    package var color: NSColor {
        switch self {
        case .label: .labelColor
        case .secondaryLabel: .secondaryLabelColor
        case .tertiaryLabel: .tertiaryLabelColor
        case .quaternaryLabel: .quaternaryLabelColor
        case .separator: .separatorColor
        case .controlAccent: .controlAccentColor
        case .selectedContentBackground: .selectedContentBackgroundColor
        case .unemphasizedSelectedContentBackground: .unemphasizedSelectedContentBackgroundColor
        case .selectedTextBackground: .selectedTextBackgroundColor
        case .alternateSelectedControlText: .alternateSelectedControlTextColor
        case .tertiarySystemFill: .tertiarySystemFill
        case .quaternarySystemFill: .quaternarySystemFill
        case .windowBackground: .windowBackgroundColor
        case .systemRed: .systemRed
        case .systemOrange: .systemOrange
        case .systemGreen: .systemGreen
        case .systemBlue: .systemBlue
        case .systemIndigo: .systemIndigo
        case .black: .black
        }
    }
}

/// Where `accent` (2.6.7) resolves from.
nonisolated package enum AccentSource: Sendable, Hashable, CaseIterable {
    /// `controlAccentColor`: the person's accent, or Fabric's asset accent while it is Multicolor. Every window.
    case system
    /// Fabric's asset accent, the values macOS returns while the person's accent is Multicolor: what renders pin.
    case multicolor

    /// 2.6.7's four `accent` values, which Fabric's asset catalogue colour named by `NSAccentColorName` holds: #1264A3,
    /// #1D9BD1, #0B4F84 and #5CC0E6 (Slack's link blues).
    package static let multicolorValues = AppearanceValues(SRGBValue(hex: 0x1264A3), SRGBValue(hex: 0x1D9BD1), SRGBValue(hex: 0x0B4F84), SRGBValue(hex: 0x5CC0E6))
}

/// A colour role of either kind: one of the card roles, which every theme shares, or one of the theme's [T] roles,
/// whose values `FabricTheme.current` holds (DESIGN.md 2.7.2). Views ask by role and never see a value.
nonisolated package enum PaintRole: Sendable, Hashable {
    /// A role of `FabricColor` itself.
    case fixed(ColourRole)
    /// A role the theme record holds.
    case theme(ThemeColourRole)

    /// The role named `name` in DESIGN.md 2.6, with 2.6.16's settled names applied.
    package init?(name: String) {
        let settled = PaintRole.settledNames[name] ?? name
        if let role = ColourRole(rawValue: settled) {
            self = .fixed(role)
        } else if let role = ThemeColourRole(rawValue: settled) {
            self = .theme(role)
        } else {
            return nil
        }
    }

    /// The role's name in 2.6.
    package var name: String {
        switch self {
        case .fixed(let role): role.rawValue
        case .theme(let role): role.rawValue
        }
    }

    /// 2.6.16: the draft names other sections still use, each with the one role it means.
    package static let settledNames: [String: String] = [
        "card": "cardBackground", "notEncryptedBadgeFill": "notEncryptedBadge", "codeBlockText": "codeText",
        "reactionCount": "reactionCountOther", "ownReactionCount": "reactionCountOwn", "placeholderText": "placeholder",
        "listSelection": "listSelected", "listSelectionText": "listSelectedText", "listSelectionNotKey": "listSelectedInactive",
        "listSelectionNotKeyText": "listSelectedInactiveText", "listSelectionEdge": "listSelectedEdge", "listTextRead": "listText",
        "listGlyph": "listMeta", "bannerText": "bodyText",
    ]
}

/// The colour roles as `NSColor`s that resolve in the appearance they draw in (DESIGN.md 2.1, 2.6, 2.7.2).
///
/// Each custom role is an `NSColor(name:dynamicProvider:)` that picks its value with `appearance.bestMatch(from:)`
/// over the four appearances; a [Sys] role returns the AppKit colour itself, so AppKit resolves it; a [T] role reads
/// `FabricTheme.current` each time it resolves, so a theme change needs no view to hold a new colour.
///
/// ```swift
/// layer.backgroundColor = FabricColor.resolved(.cardBackground, in: appearance).color.cgColor
/// label.textColor = FabricColor.color(.theme(.listText))
/// ```
nonisolated package enum FabricColor {
    /// The colour of a card role.
    package static func color(_ role: ColourRole) -> NSColor {
        color(.fixed(role))
    }

    /// The colour of a theme role.
    package static func color(_ role: ThemeColourRole) -> NSColor {
        color(.theme(role))
    }

    /// The colour of `role`: the AppKit colour itself for a role that is one system colour in all four appearances,
    /// otherwise a dynamic colour; a value of "none" resolves to clear. With `contrast` increased the dynamic colour
    /// takes the role's increased-contrast value in every appearance, as `DesignAppearance(_:contrast:)` does: offscreen
    /// no appearance reports Increase Contrast, so a view that draws with the display options passes their contrast.
    ///
    /// The colour's name is the role's, with `@increasedContrast` after it for the increased form: AppKit keeps one
    /// provider per name and an `NSTextField` hands its text back with the colour of that name, so the two forms of a
    /// role must never share one (the standard form came back for a banner made for Increase Contrast, CR-W14-55).
    package static func color(_ role: PaintRole, contrast: ContrastSetting = .standard) -> NSColor {
        if case .fixed(let fixed) = role, let system = fixed.uniformSystemColour, system != .controlAccent {
            return system.color
        }
        // A SwiftUI body that asks for a colour builds again when the running theme changes (2.7.6).
        RunningTheme.shared.observe()
        let name = contrast == .increased ? role.name + "@increasedContrast" : role.name
        return NSColor(name: NSColor.Name(name)) { appearance in
            resolved(role, in: DesignAppearance(appearance, contrast: contrast)).color
        }
    }

    /// The colour of a card role resolved in `appearance`, as sRGB numbers.
    package static func resolved(_ role: ColourRole, in appearance: DesignAppearance) -> SRGBValue {
        resolved(.fixed(role), in: appearance)
    }

    /// The colour of a theme role of `theme` resolved in `appearance`, as sRGB numbers.
    package static func resolved(_ role: ThemeColourRole, in appearance: DesignAppearance, theme: FabricTheme = .current) -> SRGBValue {
        theme.colour(role).value(in: appearance) ?? clear
    }

    /// The colour of `role` resolved in `appearance`, as sRGB numbers; clear where the role draws nothing. A content role
    /// takes the colour the theme views draw with gives it (`FabricTheme.contentColour`), else its own definition.
    package static func resolved(_ role: PaintRole, in appearance: DesignAppearance) -> SRGBValue {
        switch role {
        case .fixed(let fixed):
            FabricTheme.contentColour(fixed, in: appearance) ?? fixed.definition.value(in: appearance).map { resolved($0, in: appearance) } ?? clear
        case .theme(let themed): resolved(themed, in: appearance)
        }
    }

    /// The colour of the content role `role` with `theme` in `appearance`: the theme's when it sets one, else the role's
    /// own definition.
    package static func resolved(_ role: ColourRole, in appearance: DesignAppearance, theme: FabricTheme) -> SRGBValue {
        theme.contentColour(role, in: appearance) ?? role.definition.value(in: appearance).map { resolved($0, in: appearance) } ?? clear
    }

    /// Whether `role` draws anything in `appearance` (an edge or highlight the table gives as "none" does not, unless
    /// the theme gives it a colour).
    package static func draws(_ role: ColourRole, in appearance: DesignAppearance) -> Bool {
        FabricTheme.contentColour(role, in: appearance) != nil || role.definition.value(in: appearance) != nil
    }

    /// `value` resolved in `appearance`, as sRGB numbers.
    package static func resolved(_ value: ColourValue, in appearance: DesignAppearance) -> SRGBValue {
        switch value {
        case .srgb(let srgb): srgb
        case .system(.controlAccent): accent(in: appearance)
        case .system(let system): components(of: system.color, in: appearance)
        case .role(let role): resolved(role, in: appearance)
        case .accent(let alpha): accent(in: appearance).withAlpha(alpha)
        }
    }

    /// Where `accent` comes from while drawing: the person's system accent, or, while a render pins it, the asset
    /// accent macOS returns for Fabric when the person's accent is Multicolor (2.6.7). Renders set everything that
    /// changes the drawing so the Mac's own settings never leak in (5.4 step 4); the accent is one of them. A task
    /// local, so only the drawing inside `withValue` sees it and concurrent work keeps the system's.
    @TaskLocal package static var accentSource = AccentSource.system

    /// The accent in `appearance` from `accentSource`.
    package static func accent(in appearance: DesignAppearance) -> SRGBValue {
        switch accentSource {
        case .system: components(of: SystemColour.controlAccent.color, in: appearance)
        case .multicolor: AccentSource.multicolorValues.value(in: appearance)
        }
    }

    /// The sRGB numbers of an AppKit colour drawn in `appearance`.
    package static func components(of color: NSColor, in appearance: DesignAppearance) -> SRGBValue {
        var value = clear
        appearance.appearance.performAsCurrentDrawingAppearance {
            guard let srgb = color.usingColorSpace(.sRGB) else {
                return
            }
            value = SRGBValue(red: srgb.redComponent, green: srgb.greenComponent, blue: srgb.blueComponent, alpha: srgb.alphaComponent)
        }
        return value
    }

    /// Nothing drawn.
    package static let clear = SRGBValue(red: 0, green: 0, blue: 0, alpha: 0)
}

nonisolated extension ColourRole {
    /// The system colour the role is in every appearance, when it is one ([Sys] roles such as `glassLabel`).
    package var uniformSystemColour: SystemColour? {
        let values = definition.values
        guard case .some(.system(let first)) = values[0], values.allSatisfy({ $0 == .system(first) }) else {
            return nil
        }
        return first
    }

    /// Whether the role is a [Sys] role: the AppKit colour itself in every appearance, directly or through another
    /// [Sys] role (`focusRing` is `accent`, which is `controlAccentColor`).
    package var isSystemRole: Bool {
        definition.values.allSatisfy { value in
            switch value {
            case .some(.system): true
            case .some(.role(let other)): other != self && other.isSystemRole
            case .some(.srgb), .some(.accent), .none: false
            }
        }
    }

    /// The stroke width an edge role draws at in `appearance`, from the table's "0.5 pt", "1 pt" and "1.5 pt";
    /// roles that are fills are not strokes.
    package func strokeWidth(in appearance: DesignAppearance) -> CGFloat? {
        switch self {
        case .cardRim, .containerRim: appearance.isDark ? 1 : 0.5
        case .cardHighlight, .cardEdge, .resultCardEdge, .notEncryptedBadgeEdge, .localNoticeEdge, .glyphTileEdge, .codeBlockEdge, .composerCodeEdge,
            .inlineCodeEdge, .reactionEdge, .reactionHoverEdge, .hoverCardEdge:
            1
        case .ownReactionEdge: appearance.isHighContrast ? 1.5 : 1
        case .callTileEdge: appearance.isHighContrast ? 1 : 0.5
        default: nil
        }
    }
}

/// `cardShadow` (DESIGN.md 2.6.6): two layer shadows in light and dark, none under Increase Contrast, where
/// `cardEdge` separates the card instead (2.9.6).
nonisolated package enum CardShadow {
    /// The shadows in `appearance`, the tight one first.
    package static func shadows(in appearance: DesignAppearance) -> [ShadowValue] {
        appearance.pick(
            [ShadowValue(offsetY: 1, blur: 2, colour: SRGBValue(hex: 0x1E0028, alpha: 0.10)),
             ShadowValue(offsetY: 12, blur: 34, colour: SRGBValue(hex: 0x1E0028, alpha: 0.16))],
            [ShadowValue(offsetY: 1, blur: 2, colour: .black(alpha: 0.30)), ShadowValue(offsetY: 6, blur: 18, colour: .black(alpha: 0.22))],
            [], [])
    }
}

/// One shadow as the table writes it ("0 1 2 #1E0028 10%": x, y, blur, colour); x is always 0.
nonisolated package struct ShadowValue: Sendable, Hashable {
    /// The downward offset in points.
    package let offsetY: CGFloat
    /// The blur radius in points.
    package let blur: CGFloat
    /// The colour with its alpha.
    package let colour: SRGBValue
}

/// Standard or high contrast, the two pairs of columns of DESIGN.md 2.6.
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

/// One of the four appearances Fabric's own colours resolve in (DESIGN.md 2.6.1's four columns).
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
