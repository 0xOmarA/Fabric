/// The palette used for drawing. Only ImportedTheme is stored or exported.
nonisolated package struct FabricTheme: Equatable, Sendable {
    package internal(set) var name: String
    package internal(set) var field: ThemeField
    package internal(set) var listWash: AppearanceValues<ThemeWash>
    package let listMuted: AppearanceValues<Double>
    package var overrides: [PaintRole: AppearanceValues<SRGBValue?>] = [:]

    /// The theme every view draws with: the theme bound for a drawing (`bound`) when there is one, else the running
    /// app's (`RunningTheme`), which is Aubergine until the person chooses a theme they brought in (2.7.6).
    package static var current: FabricTheme {
        bound ?? RunningTheme.shared.theme
    }

    /// A theme bound for one drawing: a check that proves the theme is data (`themeIsDataOnly`, 2.7.5) binds a test
    /// theme with `FabricTheme.$bound.withValue(_:operation:)`, so every view built and drawn inside it reads that
    /// record, and everything outside it still reads the running theme.
    @TaskLocal package static var bound: FabricTheme?

    /// The colour the theme gives the content role `role` in `appearance`, or nil where Fabric's own value stays: always
    /// under Increase Contrast, and for every role the theme leaves out.
    package func contentColour(_ role: ColourRole, in appearance: DesignAppearance) -> SRGBValue? {
        guard !appearance.isHighContrast else {
            return nil
        }
        return overrides[.fixed(role)]?.value(in: appearance) ?? nil
    }

    /// The colour the theme views draw with now gives the content role `role` in `appearance`: the bound theme's when a
    /// drawing binds one, else the running theme's (`RunningTheme`); nil where Fabric's own value stays.
    package static func contentColour(_ role: ColourRole, in appearance: DesignAppearance) -> SRGBValue? {
        guard !appearance.isHighContrast else {
            return nil
        }
        if let bound {
            return bound.contentColour(role, in: appearance)
        }
        return RunningTheme.shared.content(role, in: appearance)
    }

    /// The four values of a theme colour role.
    package func colour(_ role: ThemeColourRole) -> AppearanceValues<SRGBValue?> {
        overrides[.theme(role)] ?? role.aubergine
    }
}

/// A value in each of the four appearances, in the tables' column order.
nonisolated package struct AppearanceValues<Value: Sendable & Equatable>: Sendable, Equatable {
    /// Aqua.
    package internal(set) var light: Value
    /// Dark Aqua.
    package internal(set) var dark: Value
    /// High-contrast Aqua.
    package let lightIncreasedContrast: Value
    /// High-contrast Dark Aqua.
    package let darkIncreasedContrast: Value

    /// The four values in column order.
    package init(_ light: Value, _ dark: Value, _ lightIncreasedContrast: Value, _ darkIncreasedContrast: Value) {
        self.light = light
        self.dark = dark
        self.lightIncreasedContrast = lightIncreasedContrast
        self.darkIncreasedContrast = darkIncreasedContrast
    }

    package func value(in appearance: DesignAppearance) -> Value {
        appearance.pick(light, dark, lightIncreasedContrast, darkIncreasedContrast)
    }

    /// The four values transformed alike.
    package func map<Other: Sendable & Equatable>(_ transform: (Value) -> Other) -> AppearanceValues<Other> {
        AppearanceValues<Other>(transform(light), transform(dark), transform(lightIncreasedContrast), transform(darkIncreasedContrast))
    }

    /// The four values in column order.
    package var all: [Value] {
        [light, dark, lightIncreasedContrast, darkIncreasedContrast]
    }
}

nonisolated extension AppearanceValues: Hashable where Value: Hashable {}

nonisolated extension AppearanceValues {
    /// Imported files can change only standard light and dark appearances.
    subscript(appearance: ThemeAppearance) -> Value {
        get {
            switch appearance {
            case .light: light
            case .dark: dark
            }
        }
        set {
            switch appearance {
            case .light: light = newValue
            case .dark: dark = newValue
            }
        }
    }
}

/// The field (2.6.2): a linear base gradient, up to five elliptical lifts, and the veil of an inactive window.
nonisolated package struct ThemeField: Equatable, Sendable {
    /// `fieldBase` in each appearance; the increased-contrast values are the flat form Reduce Transparency also draws.
    package internal(set) var base: AppearanceValues<ThemeGradient>
    /// `fieldGlow` in each appearance, drawn in order; empty where the table says "none".
    package internal(set) var lifts: AppearanceValues<[ThemeLift]>
    /// `fieldInactiveVeil`, the same in all four appearances.
    package let veil: ThemeVeil
}

/// A linear gradient: an angle in the CSS convention (0° points up, 90° to the trailing side) and its stops; or, when
/// `conic`, a CSS conic gradient round the window's centre starting from the angle, its stops by fraction of a turn.
nonisolated package struct ThemeGradient: Equatable, Sendable {
    /// The angle in degrees.
    package let angle: Double
    /// The stops, by location.
    package let stops: [ThemeGradientStop]
    /// Whether the stops go round the centre rather than along a line.
    package var conic = false
}

/// One stop of a linear gradient.
nonisolated package struct ThemeGradientStop: Equatable, Sendable {
    package let colour: SRGBValue
    /// The stop's place along the gradient line, 0 to 1.
    package let location: Double
}

/// An elliptical lift over the base: a constant colour whose alpha falls through stops placed as fractions of its
/// radii, at a centre and radii stated for a 1440 x 900 pt window.
nonisolated package struct ThemeLift: Equatable, Sendable {
    /// The centre's x at 1440 x 900, from the leading edge.
    package let centreX: Double
    /// The centre's y at 1440 x 900, from the top.
    package let centreY: Double
    /// The horizontal radius at 1440 x 900.
    package let radiusX: Double
    /// The vertical radius at 1440 x 900.
    package let radiusY: Double
    /// The lift's colour, opaque; its alpha comes from the stops.
    package let colour: SRGBValue
    /// The alpha stops, by fraction of the radii.
    package let stops: [ThemeAlphaStop]
}

/// One alpha stop of a lift.
nonisolated package struct ThemeAlphaStop: Equatable, Sendable {
    /// The alpha, 0 to 1.
    package let alpha: Double
    /// The fraction of the radii, 0 to 1.
    package let location: Double
}

/// The inactive window's veil: brightness, then saturation, applied to every field stop (the Filter Effects
/// matrices, as the mockups' CSS filter applies them).
nonisolated package struct ThemeVeil: Equatable, Sendable {
    /// The brightness factor (0.9 for 90 percent).
    package let brightness: Double
    /// The saturation factor (0.85 for 85 percent).
    package let saturation: Double

    package init(brightness: Double, saturation: Double) {
        self.brightness = brightness
        self.saturation = saturation
    }
}

/// The list wash in one appearance: three stops mixed over the field at the same window point, or an opaque fill.
nonisolated package enum ThemeWash: Equatable, Sendable {
    /// Stops from the pane's top (0) to its foot (1), each a colour with its alpha.
    case stops([ThemeGradientStop])
    /// One opaque colour that replaces the wash (light Increase Contrast).
    case opaque(SRGBValue)
}
