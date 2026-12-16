internal import Foundation

/// The theme as data (DESIGN.md 2.7, owner decision 22): every role 2.6 marks [T] with its four values, the field's
/// gradient, lifts and veil, the list wash, and the drift limits of 2.6.13.
///
/// One theme ships, `FabricTheme.aubergine`, and it is the default; the only other theme is one the person brought in as
/// a file (2.7.6), chosen in Settings › Appearance, which the running app draws with (`RunningTheme`). A theme is
/// another value of this type and changes no view, frame or layout (2.7.4). The record is `Codable` so the fixture
/// `Tests/FabricDesignTests/Fixtures/Theme-aubergine.json` holds the same values the constant does
/// (`themeRecordMatchesItsFixture`).
nonisolated package struct FabricTheme: Codable, Equatable, Sendable {
    /// The theme's name, for logs and the render sidecar; never shown to the person.
    package let name: String
    /// `fieldBase`, `fieldGlow` and `fieldInactiveVeil` (2.6.2).
    package let field: ThemeField
    /// Every [T] colour role, each with four values.
    package let colours: ThemeColours
    /// `listWash` (2.6.5): three stops over the field, or an opaque fill.
    package let listWash: AppearanceValues<ThemeWash>
    /// `listMuted` (2.6.5): the opacity of a muted or held row.
    package let listMuted: AppearanceValues<Double>
    /// 2.6.13's limits for the field, the list pane, the selected row and dark content.
    package let driftLimits: ThemeDriftLimits
    /// The content roles of 2.6.6 to 2.6.10 a theme brought in as a file sets (2.7.6), by role name: its colour in light
    /// and dark, none under Increase Contrast, where Fabric's own values stay. Built-in themes set none, and their records
    /// leave the key out.
    package var content: [String: AppearanceValues<ThemeColour?>]? = nil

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
        return content?[role.rawValue]?.value(in: appearance)?.value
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
        colours[role].map { $0?.value }
    }
}

/// A value in each of the four appearances, in the tables' column order.
nonisolated package struct AppearanceValues<Value: Sendable & Equatable>: Sendable, Equatable {
    /// Aqua.
    package let light: Value
    /// Dark Aqua.
    package let dark: Value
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

    /// The value in `appearance`.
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

nonisolated extension AppearanceValues: Codable where Value: Codable {
    /// The fixture's keys, the columns of 2.6's tables.
    private enum CodingKeys: String, CodingKey {
        /// Aqua.
        case light
        /// Dark Aqua.
        case dark
        /// High-contrast Aqua.
        case lightIncreasedContrast = "lightIC"
        /// High-contrast Dark Aqua.
        case darkIncreasedContrast = "darkIC"
    }
}

/// A theme colour as 2.6 writes it, "#4A154B" or "#502452 84%"; it encodes to the same text, so the fixture reads
/// like the tables.
nonisolated package struct ThemeColour: Sendable, Equatable, Codable {
    /// The sRGB value with its alpha.
    package let value: SRGBValue

    /// An opaque or translucent colour from `0xRRGGBB`.
    package init(_ hex: UInt32, alpha: Double = 1) {
        value = SRGBValue(hex: hex, alpha: alpha)
    }

    /// A theme colour from numbers, for veiled and resolved values.
    package init(value: SRGBValue) {
        self.value = value
    }

    /// White at an alpha ("white 6%").
    package static func white(_ alpha: Double) -> ThemeColour {
        ThemeColour(0xFFFFFF, alpha: alpha)
    }

    /// The text form: `#RRGGBB`, then the alpha as a percentage when it is not opaque.
    package var text: String {
        let hex = "#" + String(value.hex, radix: 16, uppercase: true).leftPadded(to: 6)
        guard value.alpha < 1 else {
            return hex
        }
        let percent: Double = Double((value.alpha * 1000).rounded()) / 10
        let whole = percent == percent.rounded()
        let number: String = whole ? String(Int(percent)) : String(percent)
        return hex + " " + number + "%"
    }

    /// Reads the text form.
    package init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        let text = try container.decode(String.self)
        guard let parsed = ThemeColour(text: text) else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "not a theme colour: \(text)")
        }
        self = parsed
    }

    /// Writes the text form.
    package func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(text)
    }

    /// The colour `text` names, or nil when it is not "#RRGGBB" with an optional " NN%".
    package init?(text: String) {
        let parts = text.split(separator: " ")
        guard let first = parts.first, first.hasPrefix("#"), first.count == 7, let hex = UInt32(first.dropFirst(), radix: 16) else {
            return nil
        }
        var alpha = 1.0
        if parts.count == 2 {
            guard parts[1].hasSuffix("%"), let percent = Double(parts[1].dropLast()) else {
                return nil
            }
            alpha = percent / 100
        } else if parts.count != 1 {
            return nil
        }
        self.init(hex, alpha: alpha)
    }
}

/// Hex text padding for theme colours.
nonisolated extension String {
    /// The string with zeros before it up to `width` characters.
    fileprivate func leftPadded(to width: Int) -> String {
        count >= width ? self : String(repeating: "0", count: width - count) + self
    }
}

/// The field (2.6.2): a linear base gradient, up to five elliptical lifts, and the veil of an inactive window.
nonisolated package struct ThemeField: Codable, Equatable, Sendable {
    /// `fieldBase` in each appearance; the increased-contrast values are the flat form Reduce Transparency also draws.
    package let base: AppearanceValues<ThemeGradient>
    /// `fieldGlow` in each appearance, drawn in order; empty where the table says "none".
    package let lifts: AppearanceValues<[ThemeLift]>
    /// `fieldInactiveVeil`, the same in all four appearances.
    package let veil: ThemeVeil
}

/// A linear gradient: an angle in the CSS convention (0° points up, 90° to the trailing side) and its stops; or, when
/// `conic`, a CSS conic gradient round the window's centre starting from the angle, its stops by fraction of a turn.
nonisolated package struct ThemeGradient: Codable, Equatable, Sendable {
    /// The angle in degrees.
    package let angle: Double
    /// The stops, by location.
    package let stops: [ThemeGradientStop]
    /// Whether the stops go round the centre rather than along a line.
    package var conic: Bool? = nil
}

/// One stop of a linear gradient.
nonisolated package struct ThemeGradientStop: Codable, Equatable, Sendable {
    /// The colour at the stop.
    package let colour: ThemeColour
    /// The stop's place along the gradient line, 0 to 1.
    package let location: Double
}

/// An elliptical lift over the base: a constant colour whose alpha falls through stops placed as fractions of its
/// radii, at a centre and radii stated for a 1440 x 900 pt window.
nonisolated package struct ThemeLift: Codable, Equatable, Sendable {
    /// The centre's x at 1440 x 900, from the leading edge.
    package let centreX: Double
    /// The centre's y at 1440 x 900, from the top.
    package let centreY: Double
    /// The horizontal radius at 1440 x 900.
    package let radiusX: Double
    /// The vertical radius at 1440 x 900.
    package let radiusY: Double
    /// The lift's colour, opaque; its alpha comes from the stops.
    package let colour: ThemeColour
    /// The alpha stops, by fraction of the radii.
    package let stops: [ThemeAlphaStop]
}

/// One alpha stop of a lift.
nonisolated package struct ThemeAlphaStop: Codable, Equatable, Sendable {
    /// The alpha, 0 to 1.
    package let alpha: Double
    /// The fraction of the radii, 0 to 1.
    package let location: Double
}

/// The inactive window's veil: brightness, then saturation, applied to every field stop (the Filter Effects
/// matrices, as the mockups' CSS filter applies them).
nonisolated package struct ThemeVeil: Codable, Equatable, Sendable {
    /// The brightness factor (0.9 for 90 percent).
    package let brightness: Double
    /// The saturation factor (0.85 for 85 percent).
    package let saturation: Double

    /// A veil.
    package init(brightness: Double, saturation: Double) {
        self.brightness = brightness
        self.saturation = saturation
    }
}

/// The list wash in one appearance: three stops mixed over the field at the same window point, or an opaque fill.
nonisolated package enum ThemeWash: Codable, Equatable, Sendable {
    /// Stops from the pane's top (0) to its foot (1), each a colour with its alpha.
    case stops([ThemeWashStop])
    /// One opaque colour that replaces the wash (light Increase Contrast).
    case opaque(ThemeColour)
}

nonisolated extension ThemeWash {
    /// The fixture's keys: `{"stops": [...]}` or `{"opaque": "#552557"}`.
    private enum CodingKeys: String, CodingKey {
        /// The stops of a gradient wash.
        case stops
        /// An opaque wash.
        case opaque
    }

    /// Reads either form.
    package init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        if let colour = try container.decodeIfPresent(ThemeColour.self, forKey: .opaque) {
            self = .opaque(colour)
        } else {
            self = .stops(try container.decode([ThemeWashStop].self, forKey: .stops))
        }
    }

    /// Writes the form it is.
    package func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .opaque(let colour): try container.encode(colour, forKey: .opaque)
        case .stops(let stops): try container.encode(stops, forKey: .stops)
        }
    }
}

/// One stop of the list wash.
nonisolated package struct ThemeWashStop: Codable, Equatable, Sendable {
    /// The wash colour with its alpha.
    package let colour: ThemeColour
    /// The stop's height in the pane, 0 at the top and 1 at the foot.
    package let location: Double
}

/// 2.6.13's drift limits as data, so a later theme declares its own.
nonisolated package struct ThemeDriftLimits: Codable, Equatable, Sendable {
    /// One row per mode and region.
    package let regions: [ThemeDriftLimit]
    /// The neutral limit for dark content.
    package let neutral: NeutralLimit

    /// The limit for `region` in `mode`.
    package func limit(_ region: DriftRegion, _ mode: DriftMode) -> ThemeDriftLimit? {
        regions.first { $0.region == region && $0.mode == mode }
    }
}

/// Light or dark, the two modes 2.6.13 gives limits for.
nonisolated package enum DriftMode: String, Codable, Equatable, Sendable, CaseIterable {
    /// Light, both contrasts.
    case light
    /// Dark, both contrasts.
    case dark
}

/// The regions `ThemeDriftCheck` samples.
nonisolated package enum DriftRegion: String, Codable, Equatable, Sendable, CaseIterable {
    /// The band, the rail and the gutters.
    case field
    /// The list pane.
    case listPane
    /// The selected row's fill, the inactive one included.
    case selectedRow
}

/// One row of 2.6.13's table.
nonisolated package struct ThemeDriftLimit: Codable, Equatable, Sendable {
    /// The mode.
    package let mode: DriftMode
    /// The region.
    package let region: DriftRegion
    /// The hue band's lower end in degrees.
    package let hueLower: Double
    /// The hue band's upper end in degrees.
    package let hueUpper: Double
    /// Under this chroma a pixel has no meaningful hue and passes the hue test.
    package let chromaFloor: Double
    /// The lightness ceiling, where the table gives one.
    package let lightnessMax: Double?
    /// The chroma ceiling.
    package let chromaMax: Double

    /// Whether `colour` lies inside the limit, and if not, why.
    package func judge(_ colour: SRGBValue) -> DriftVerdict {
        let lch = colour.oklch
        var reasons: [DriftReason] = []
        if lch.chroma >= chromaFloor, !lch.hue(isWithin: hueLower, hueUpper) {
            reasons.append(.hue)
        }
        if let lightnessMax, lch.lightness > lightnessMax {
            reasons.append(.lightness)
        }
        if lch.chroma > chromaMax {
            reasons.append(.chroma)
        }
        return reasons.isEmpty ? .admitted : .rejected(reasons)
    }
}

/// The neutral limit for dark content (`darkCardIsNeutral`).
nonisolated package struct NeutralLimit: Codable, Equatable, Sendable {
    /// The chroma ceiling.
    package let chromaMax: Double
    /// From this chroma on, the hue must lie in the band.
    package let hueChroma: Double
    /// The band's lower end in degrees.
    package let hueLower: Double
    /// The band's upper end in degrees.
    package let hueUpper: Double

    /// A neutral limit.
    package init(chromaMax: Double, hueChroma: Double, hueLower: Double, hueUpper: Double) {
        self.chromaMax = chromaMax
        self.hueChroma = hueChroma
        self.hueLower = hueLower
        self.hueUpper = hueUpper
    }

    /// Whether `colour` is neutral by this limit.
    package func judge(_ colour: SRGBValue) -> DriftVerdict {
        let lch = colour.oklch
        var reasons: [DriftReason] = []
        if lch.chroma > chromaMax {
            reasons.append(.chroma)
        }
        if lch.chroma >= hueChroma, !lch.hue(isWithin: hueLower, hueUpper) {
            reasons.append(.hue)
        }
        return reasons.isEmpty ? .admitted : .rejected(reasons)
    }
}

/// What a drift limit says about one colour.
nonisolated package enum DriftVerdict: Sendable, Equatable {
    /// Inside the limit.
    case admitted
    /// Outside it, for these reasons in the table's order (hue, lightness, chroma).
    case rejected([DriftReason])
}

/// Why a colour lies outside a drift limit.
nonisolated package enum DriftReason: String, Sendable, Equatable {
    /// Its hue is outside the band while its chroma is at or above the floor.
    case hue
    /// It is lighter than the ceiling.
    case lightness
    /// It is more saturated than the ceiling.
    case chroma
}
