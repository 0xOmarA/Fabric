import AppKit
import FabricTestHarness
import FabricUI
import Foundation

/// `ColourAudit`'s palette built from FabricUI, the only owner of the colour tokens (DESIGN.md 5.5): every card role of
/// `ColourRole`, every theme role of the Aubergine theme, the [Sys] colours AppKit draws directly and the monogram hues,
/// each resolved in the four appearances by `FabricColor`, with the traits the audit's placement rules read.
enum ColourPalettes {
    /// The four appearances, as the harness and FabricUI name them.
    static let variants: [AppearanceVariant: FabricUI.DesignAppearance] = [
        AppearanceVariant(appearance: .light, contrast: .standard): .light,
        AppearanceVariant(appearance: .dark, contrast: .standard): .dark,
        AppearanceVariant(appearance: .light, contrast: .high): .highContrastLight,
        AppearanceVariant(appearance: .dark, contrast: .high): .highContrastDark,
    ]

    /// The red roles of 5.5.
    static let red: Set<String> = ["failure", "destructive", "destructiveFill", "listFailure", "listFailureOnSelected", "systemRed"]
    /// The theme's two card marks (principle 13).
    static let cardMarks: Set<String> = ["tabUnderline", "jumpFlashTint", "jumpFlashBar"]
    /// The label roles text and glyphs on glass use (2.9.7 rule 7, C55, C56).
    static let glassLabels: Set<String> = [
        "label", "secondaryLabel", "tertiaryLabel", "quaternaryLabel", "glassLabel", "glassSecondary", "placeholder", "disabledGlyph", "glassFill",
        "headerGlyph",
    ]
    /// 2.9.2's status tints and the glyph on a tinted control.
    static let glassStatus: Set<String> = ["callActive", "destructive", "destructiveFill", "primaryGreen", "onPrimary"]
    /// The surfaces 5.5 names for the dark rule: cards, rows, pills, code blocks, dividers, hover fills, notice bands.
    static let surfaces: Set<String> = [
        "cardBackground", "cardRim", "cardHighlight", "cardEdge", "hairline", "rowHover", "tileFill", "controlEdge", "skeleton", "notEncryptedBadge",
        "notEncryptedBadgeEdge", "resultCard", "resultCardEdge", "localNoticeFill", "localNoticeEdge", "glyphTileFill", "glyphTileEdge", "reactionFill",
        "reactionEdge", "codeBlockFill", "codeBlockEdge", "inlineCodeFill", "inlineCodeEdge", "floatingPillOpaque", "separator", "windowBackground",
        "tertiarySystemFill", "quaternarySystemFill",
    ]
    /// The role names a view records when it uses red on purpose.
    static let redAllowed: Set<String> = ["failure", "destructive", "destructiveFill", "listFailure", "listFailureOnSelected"]

    /// The palette of the Aubergine theme.
    static var fabric: ColourRolePalette {
        let theme = FabricTheme.aubergine
        var roles: [FabricTestHarness.ColourRole] = []
        for role in FabricUI.ColourRole.allCases {
            roles.append(made(role.rawValue, theme: theme) { FabricColor.resolved(role, in: $0, theme: theme) })
        }
        for role in ThemeColourRole.allCases {
            roles.append(made(role.rawValue, theme: theme, isTheme: true) { FabricColor.resolved(role, in: $0, theme: theme) })
        }
        for system in SystemColour.allCases {
            roles.append(made(system.rawValue, theme: theme, aliases: catalogNames(of: system)) { FabricColor.resolved(.system(system), in: $0) })
        }
        let hues = MonogramPalette.hues.flatMap { [$0.top, $0.bottom] }.map(Self.srgb)
        roles.append(FabricTestHarness.ColourRole(name: "monogram", values: Dictionary(uniqueKeysWithValues: variants.keys.map { ($0, hues) }), traits: [.colouredMark]))
        return ColourRolePalette(roles: roles, redAllowedRoles: redAllowed)
    }

    /// One role named `name` resolved by `resolve` in the four appearances, with its traits.
    private static func made(
        _ name: String, theme: FabricTheme, isTheme: Bool = false, aliases: Set<String> = [], _ resolve: (FabricUI.DesignAppearance) -> SRGBValue
    ) -> FabricTestHarness.ColourRole {
        let values = Dictionary(uniqueKeysWithValues: variants.map { variant, appearance in (variant, [srgb(resolve(appearance))]) })
        var traits: Set<RoleTrait> = []
        if isTheme { traits.insert(.theme) }
        if cardMarks.contains(name) { traits.insert(.cardMark) }
        if red.contains(name) { traits.insert(.red) }
        if name == "newLine" { traits.insert(.newLine) }
        if glassLabels.contains(name) { traits.insert(.glassLabel) }
        if glassStatus.contains(name) { traits.insert(.glassStatus) }
        if !surfaces.contains(name) { traits.insert(.colouredMark) }
        if case .admitted = theme.driftLimits.neutral.judge(resolve(.dark)) { traits.insert(.neutralInDark) }
        return FabricTestHarness.ColourRole(name: name, values: values, traits: traits, aliases: aliases)
    }

    /// The name a sidecar records for `system` when AppKit draws it: its catalog colour's name (`labelColor` for
    /// `label`); none for a colour that is not a catalog colour (`black`).
    static func catalogNames(of system: SystemColour) -> Set<String> {
        let colour = system.color
        return colour.type == .catalog ? [colour.colorNameComponent] : []
    }

    /// FabricUI's sRGB numbers as the harness's colour.
    static func srgb(_ value: SRGBValue) -> SRGBColour {
        SRGBColour(red: Double(value.red), green: Double(value.green), blue: Double(value.blue), alpha: Double(value.alpha))
    }
}
