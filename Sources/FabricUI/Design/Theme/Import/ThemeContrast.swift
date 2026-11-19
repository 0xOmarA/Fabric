package import QuartzCore

/// A pair under its floor in a theme's palette (DESIGN.md 2.6.12, 2.7.6), with the colour the theme set that Fabric
/// would move and where moving it along OKLab lightness first passes.
nonisolated package struct ThemeContrastFailure: Sendable, Equatable, CustomStringConvertible {
    /// The palette.
    package let appearance: ThemeAppearance
    /// What the pair is, as 2.6.12's table names it ("body text on a hovered row").
    package let what: String
    /// The role whose colour would move: the pair's text when the theme set it, else the first layer it set, else the
    /// surface beneath.
    package let role: String
    /// The role's line in the file.
    package let line: Int
    /// The pair's ratio now.
    package let ratio: CGFloat
    /// The ratio it needs.
    package let required: CGFloat
    /// The role's nearest colour at which the pair passes, keeping its hue, chroma and alpha; nil when no lightness
    /// passes.
    package let nearest: SRGBValue?

    /// "line 12: dark: body text on a hovered row is 3.9:1, under 7:1 (`bodyText` …)".
    package var description: String {
        let found = "\((Double(ratio) * 10).rounded() / 10)"
        let needed = required == required.rounded() ? "\(Int(required))" : "\(Double(required))"
        let offer = nearest.map { ", the nearest passing colour is \(ThemeColourText.text($0))" } ?? ", and no lightness of it passes"
        return "line \(line): \(appearance.rawValue): \(what) is \(found):1, under \(needed):1 (“\(role)”\(offer))"
    }
}

/// The contrast check of a theme a person brings in (2.6.12, 2.7.6): every registered pair that a colour the palette
/// sets takes part in, as the text, a layer or the surface beneath, at the floor 2.6.12 gives it, in the palette's
/// appearance; each role the palette leaves out takes Fabric's own colour. Calls are Fabric's own and not checked here.
nonisolated package enum ThemeContrast {
    /// The failing pairs of `theme`, with each role's line from `lines` (`ThemeFileReading.lines`).
    package static func failures(of theme: ImportedTheme, lines: [ThemeAppearance: [String: Int]] = [:]) -> [ThemeContrastFailure] {
        var failures: [ThemeContrastFailure] = []
        for appearance in ThemeAppearance.allCases {
            guard let palette = theme.palettes[appearance] else {
                continue
            }
            let colours = Colours(palette: palette, appearance: appearance.appearance)
            for pair in ContrastRules.pairs where pair.base != .callStage {
                guard let role = colours.movable(in: pair) else {
                    continue
                }
                let ratio = colours.ratio(of: pair)
                let required = pair.kind.required(in: appearance.appearance)
                guard ratio < required else {
                    continue
                }
                failures.append(
                    ThemeContrastFailure(
                        appearance: appearance, what: pair.what, role: role, line: lines[appearance]?[role] ?? 1, ratio: ratio, required: required,
                        nearest: colours.nearestPassing(pair, moving: role)))
            }
        }
        return failures
    }

    /// `theme` with the roles `failures` name moved to where every pair they take part in passes, each change recorded
    /// with the colour the file gave. A role several pairs need moved is moved again until all of them pass, at most a
    /// few times; a role no lightness rescues is left as it was.
    package static func adjusting(_ theme: ImportedTheme, _ failures: [ThemeContrastFailure]) -> ImportedTheme {
        let accepted = Set(failures.map { "\($0.appearance.rawValue)/\($0.role)" })
        var current = theme
        for _ in 0..<6 {
            let remaining = Self.failures(of: current).filter { accepted.contains("\($0.appearance.rawValue)/\($0.role)") && $0.nearest != nil }
            guard !remaining.isEmpty else {
                break
            }
            var palettes = current.palettes
            var adjustments = current.adjustments
            for failure in remaining {
                guard let nearest = failure.nearest, let from = palettes[failure.appearance]?.colours[failure.role] else {
                    continue
                }
                palettes[failure.appearance]?.colours[failure.role] = nearest
                if !adjustments.contains(where: { $0.appearance == failure.appearance && $0.role == failure.role }) {
                    adjustments.append(ThemeAdjustment(appearance: failure.appearance, role: failure.role, from: theme.palettes[failure.appearance]?.colours[failure.role] ?? from))
                }
            }
            current = ImportedTheme(name: theme.name, author: theme.author, palettes: palettes, adjustments: adjustments)
        }
        return current
    }

    /// One palette's colours over Fabric's own.
    private struct Colours {
        /// The palette.
        let palette: ThemePalette
        /// Its appearance.
        let appearance: DesignAppearance

        /// The colour of `role`: the palette's, else Fabric's.
        func colour(_ role: PaintRole, overriding override: (name: String, colour: SRGBValue)? = nil) -> SRGBValue {
            let name = Self.name(of: role)
            if let override, override.name == name {
                return override.colour
            }
            if let set = palette.colours[name] {
                return set
            }
            switch role {
            case .fixed(let fixed): return FabricColor.resolved(fixed, in: appearance)
            case .theme(let themed): return FabricColor.resolved(themed, in: appearance, theme: .aubergine)
            }
        }

        /// The colour of a pair's base: the card's, the list pane's or the field's as the palette sets them (the
        /// lighter end of the field), else Aubergine's at its lightest pixel.
        func base(_ base: ContrastBase, overriding override: (name: String, colour: SRGBValue)? = nil) -> SRGBValue {
            func set(_ name: String) -> SRGBValue? {
                override?.name == name ? override?.colour : palette.colours[name]
            }
            switch base {
            case .card:
                return colour(.fixed(.cardBackground), overriding: override)
            case .pane:
                return set(ThemeSurface.listPane.rawValue) ?? ContrastRules.baseColour(.pane, in: appearance, theme: .aubergine)
            case .field, .fieldUnderOwnAvatar:
                let ends = [ThemeSurface.field, .fieldEnd].compactMap { set($0.rawValue) }
                return ends.max { $0.relativeLuminance < $1.relativeLuminance } ?? ContrastRules.baseColour(base, in: appearance, theme: .aubergine)
            case .callStage:
                return FabricColor.resolved(.callStage, in: appearance)
            }
        }

        /// The ratio of `pair`, with one colour overridden when given.
        func ratio(of pair: ContrastPair, overriding override: (name: String, colour: SRGBValue)? = nil) -> CGFloat {
            ContrastRules.ratio(
                of: pair, resolve: { colour($0, overriding: override) }, base: { base($0, overriding: override) },
                muted: CGFloat(FabricTheme.aubergine.listMuted.value(in: appearance)))
        }

        /// The role of `pair` the palette sets that a failure would move, or nil when the palette sets none of it.
        func movable(in pair: ContrastPair) -> String? {
            for role in [pair.text] + pair.layers where palette.colours[Self.name(of: role)] != nil {
                return Self.name(of: role)
            }
            return Self.surfaces(of: pair.base).first { palette.colours[$0] != nil }
        }

        /// The colour of `role` nearest its own at which `pair` passes, moving only OKLab lightness, or nil.
        func nearestPassing(_ pair: ContrastPair, moving role: String) -> SRGBValue? {
            guard let current = palette.colours[role] else {
                return nil
            }
            let required = pair.kind.required(in: appearance)
            let start = current.oklch
            var best: (distance: CGFloat, colour: SRGBValue)?
            for target in [CGFloat(1), 0] {
                let candidate = { (lightness: CGFloat) in
                    SRGBValue(oklch: OKLCHValue(lightness: lightness, chroma: start.chroma, hue: start.hue), alpha: current.alpha)
                }
                guard ratio(of: pair, overriding: (role, candidate(target))) >= required else {
                    continue
                }
                var passing = target, failing = start.lightness
                for _ in 0..<24 {
                    let middle = (passing + failing) / 2
                    if ratio(of: pair, overriding: (role, candidate(middle))) >= required {
                        passing = middle
                    } else {
                        failing = middle
                    }
                }
                let distance = abs(passing - start.lightness)
                if best.map({ distance < $0.distance }) ?? true {
                    best = (distance, Self.rounded(candidate(passing), towards: target, passing: { ratio(of: pair, overriding: (role, $0)) >= required }))
                }
            }
            return best?.colour
        }

        /// `colour` at byte precision, as the file will write it, nudged one step further toward `target` while the
        /// rounding lost the pass.
        static func rounded(_ colour: SRGBValue, towards target: CGFloat, passing: (SRGBValue) -> Bool) -> SRGBValue {
            var value = ThemeColourText.colour(ThemeColourText.text(colour)) ?? colour
            for _ in 0..<8 where !passing(value) {
                let step: CGFloat = target > 0.5 ? 1 / 255 : -1 / 255
                let nudged = SRGBValue(
                    red: min(max(value.red + step, 0), 1), green: min(max(value.green + step, 0), 1), blue: min(max(value.blue + step, 0), 1),
                    alpha: value.alpha)
                value = ThemeColourText.colour(ThemeColourText.text(nudged)) ?? nudged
            }
            return value
        }

        /// The name of `role` in a theme file.
        static func name(of role: PaintRole) -> String {
            switch role {
            case .fixed(let fixed): fixed.rawValue
            case .theme(let themed): themed.rawValue
            }
        }

        /// The settable names of a base.
        static func surfaces(of base: ContrastBase) -> [String] {
            switch base {
            case .card: [ColourRole.cardBackground.rawValue]
            case .pane: [ThemeSurface.listPane.rawValue]
            case .field, .fieldUnderOwnAvatar: [ThemeSurface.field.rawValue, ThemeSurface.fieldEnd.rawValue]
            case .callStage: []
            }
        }
    }
}

nonisolated extension ImportedTheme {
    /// Aubergine written as a theme file (2.7.6's round trip): in light and in dark, every theme role and content role a
    /// theme may set that Aubergine gives a plain colour, the field's first and last stops and the opaque list pane.
    /// Roles that take another role's colour or the system accent follow them, and the field's glows are not part of the
    /// format, so a file holds what a person can set, as Aubergine sets it.
    package static var aubergine: ImportedTheme {
        var palettes: [ThemeAppearance: ThemePalette] = [:]
        let theme = FabricTheme.aubergine
        for appearance in ThemeAppearance.allCases {
            var colours: [String: SRGBValue] = [:]
            for role in ThemeRoleCatalog.settable {
                switch role {
                case .theme(let themed):
                    if let value = theme.colour(themed).value(in: appearance.appearance) {
                        colours[role.name] = value
                    }
                case .content(let content):
                    if case .some(.srgb(let value)) = content.definition.value(in: appearance.appearance) {
                        colours[role.name] = value
                    }
                case .surface(.field):
                    if let first = theme.field.base.value(in: appearance.appearance).stops.first {
                        colours[role.name] = first.colour.value
                    }
                case .surface(.fieldEnd):
                    if let last = theme.field.base.value(in: appearance.appearance).stops.last {
                        colours[role.name] = last.colour.value
                    }
                case .surface(.listPane):
                    if let opaque = theme.colour(.listWashOpaque).value(in: appearance.appearance) {
                        colours[role.name] = opaque
                    }
                }
            }
            palettes[appearance] = ThemePalette(colours)
        }
        return ImportedTheme(name: "Aubergine", author: "Fabric", palettes: palettes)
    }
}
