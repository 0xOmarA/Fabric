internal import Foundation

/// A theme the person brought in, as the running app draws it (DESIGN.md 2.7.6): Aubergine's record with the file's
/// colours in light and in dark; Increase Contrast keeps Fabric's own values in both, as does every role the file leaves
/// out. The roles the file sets that this Fabric does not draw from a theme are named, so the pane can say which colours
/// were not applied: `link` and `mentionOtherText`, which the transcript bakes into its lines once per text size and
/// appearance (`TextInks.roles`), so a theme switch or Increase Contrast would not reach them.
nonisolated package struct AppliedTheme: Sendable, Equatable {
    /// The record views draw with.
    package let theme: FabricTheme
    /// The role names the file sets that this Fabric does not apply, sorted, each once.
    package let notApplied: [String]
}

nonisolated extension ImportedTheme {
    /// The theme as the running app draws it: each theme role the file sets takes its colour in the palette's appearance;
    /// `field` and `fieldEnd` replace the field's gradient there (flat in `field` without `fieldEnd`) and drop its glows;
    /// `listPane` makes the list pane one opaque fill; each content role takes its colour in the palette's appearance
    /// (`FabricTheme.overrides`).
    package var applied: AppliedTheme {
        var notApplied: Set<String> = []
        var theme = FabricTheme.aubergine
        theme.name = name
        for appearance in ThemeAppearance.allCases {
            guard let palette = palettes[appearance] else {
                continue
            }
            for (name, colour) in palette.colours {
                let value = Self.drawingColour(colour)
                switch ThemeRoleCatalog.status(of: name) {
                case .settable(.theme(let role)):
                    theme.overrides[.theme(role), default: role.aubergine][appearance] = value
                case .settable(.surface(.listPane)):
                    theme.listWash[appearance] = .opaque(value)
                case .settable(.surface(.field)), .settable(.surface(.fieldEnd)):
                    break
                case .settable(.content(let role)) where !Self.bakedIntoTheTranscript.contains(role):
                    theme.overrides[.fixed(role), default: .init(nil, nil, nil, nil)][appearance] = value
                case .settable(.content), .fabricsOwn, .unknown:
                    notApplied.insert(name)
                }
            }
            let field = palette.colours[ThemeSurface.field.rawValue]
            let end = palette.colours[ThemeSurface.fieldEnd.rawValue]
            if field != nil || end != nil {
                let base = theme.field.base[appearance]
                let top = field ?? base.stops.first?.colour ?? FabricColor.clear
                theme.field.base[appearance] = ThemeGradient(angle: base.angle, stops: [
                    ThemeGradientStop(colour: Self.drawingColour(top), location: 0),
                    ThemeGradientStop(colour: Self.drawingColour(end ?? top), location: 1),
                ])
                theme.field.lifts[appearance] = []
            }
        }
        return AppliedTheme(theme: theme, notApplied: notApplied.sorted())
    }

    /// Preserve the drawing precision of existing palettes (8-bit RGB and tenths of a percent opacity).
    private static func drawingColour(_ colour: SRGBValue) -> SRGBValue {
        SRGBValue(hex: colour.hex, alpha: (colour.alpha * 1000).rounded() / 1000)
    }

    /// The content roles the transcript bakes into its lines (`TextInks.roles`), which a theme does not set.
    static let bakedIntoTheTranscript: Set<ColourRole> = [.link, .mentionOtherText]
}
