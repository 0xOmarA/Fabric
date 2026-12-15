import AppKit
import FabricTextLayout
import FabricUI
import Foundation
import Testing

/// Checks theme colours, scalable type and symbol rendering.
@Suite
struct DesignTokenTests {
    /// The theme fixture's field, lifts, wash, muted opacity and drift limits are 2.6.2's, 2.6.5's and 2.6.13's
    /// numbers: the light near-flat 100° base, the dark 180° base, the flat increased-contrast forms, dark's two lifts
    /// in drawing order and none in light, the 90 and 85 percent veil, the three wash stops per mode with light's
    /// opaque increased-contrast wash and dark's stops at 92 percent, 72 percent muting in light, Slack's 75 in dark and
    /// 80 under Increase Contrast, and the six region rows with the neutral limit.
    @Test func themeFieldWashAndLimitsMatchTheSpec() throws {
        // Arrange
        let theme = try ThemeFixture.decoded()

        // Act
        let base = theme.field.base.map { gradient in gradient.stops.map { "\($0.colour.text)@\($0.location)" } }
        let lifts = theme.field.lifts.map { $0.map { "\($0.colour.text) \($0.centreX),\($0.centreY) \($0.radiusX)x\($0.radiusY) \($0.stops.map { "\($0.alpha)@\($0.location)" })" } }
        let washes = theme.listWash.map { wash -> [String] in
            switch wash {
            case .opaque(let colour): ["opaque " + colour.text]
            case .stops(let stops): stops.map { "\($0.colour.text)@\($0.location)" }
            }
        }

        // Assert
        #expect(theme.field.base.all.map(\.angle) == [100, 180, 100, 100])
        #expect(base.light == ["#4A154B@0.0", "#3F0E40@0.7", "#3A0C3B@1.0"])
        #expect(base.dark == ["#28062A@0.0", "#260528@1.0"])
        #expect(base.lightIncreasedContrast == ["#3F0E40@0.0", "#3A0C3B@1.0"])
        #expect(base.darkIncreasedContrast == ["#3A0E3F@0.0", "#2C0830@0.6", "#250427@1.0"])
        #expect(lifts.light.isEmpty && lifts.lightIncreasedContrast.isEmpty && lifts.darkIncreasedContrast.isEmpty)
        #expect(lifts.dark == [
            "#3A0E3E 1440.0,900.0 700.0x420.0 [\"0.85@0.0\", \"0.0@0.8\"]",
            "#431249 330.0,-40.0 800.0x760.0 [\"1.0@0.0\", \"0.7@0.4\", \"0.33@0.7\", \"0.0@0.95\"]",
        ])
        #expect(theme.field.veil == ThemeVeil(brightness: 0.9, saturation: 0.85))
        #expect(washes.light == ["#5A315D 84%@0.0", "#542457 86%@0.5", "#4C164D 88%@1.0"])
        #expect(washes.dark == ["#1E1122 86%@0.0", "#1C0F20 87%@0.5", "#180D1C 89%@1.0"])
        #expect(washes.lightIncreasedContrast == ["opaque #552557"])
        #expect(washes.darkIncreasedContrast == ["#1E1122 92%@0.0", "#1C0F20 92%@0.5", "#180D1C 92%@1.0"])
        #expect(theme.listMuted.all == [0.72, 0.75, 0.80, 0.80])
        #expect(theme.driftLimits.limit(.field, .dark).map { [$0.hueLower, $0.hueUpper, $0.chromaFloor, $0.lightnessMax ?? -1, $0.chromaMax] } == [312, 330, 0.02, 0.31, 0.11])
        #expect(theme.driftLimits.limit(.listPane, .dark).map { [$0.hueLower, $0.hueUpper, $0.lightnessMax ?? -1, $0.chromaMax] } == [312, 330, 0.24, 0.06])
        #expect(theme.driftLimits.limit(.selectedRow, .dark).map { [$0.lightnessMax ?? -1, $0.chromaMax] } == [0.47, 0.145])
        #expect(theme.driftLimits.limit(.field, .light).map { [$0.hueLower, $0.hueUpper, $0.lightnessMax ?? -1, $0.chromaMax] } == [318, 334, 0.33, 0.12])
        #expect(theme.driftLimits.limit(.listPane, .light).map { [$0.lightnessMax ?? -1, $0.chromaMax] } == [0.40, 0.11])
        #expect(theme.driftLimits.limit(.selectedRow, .light).map { [$0.hueLower, $0.hueUpper, $0.chromaMax] } == [312, 334, 0.09])
        #expect(theme.driftLimits.limit(.selectedRow, .light)?.lightnessMax == nil)
        #expect(theme.driftLimits.neutral == NeutralLimit(chromaMax: 0.015, hueChroma: 0.005, hueLower: 220, hueUpper: 290))
    }

    /// Seven steps with body sizes 11, 12, 13, 15, 17, 21 and 30 pt, the default the fourth with three on either side,
    /// ⌘+ and ⌘− move one step and stop at the ends, and the top factor is exactly 2.0.
    @Test func transcriptScaleHasSevenStepsWithFifteenInTheMiddle() {
        // Arrange
        let steps = TranscriptScale.allCases

        // Act
        let sizes = steps.map(\.bodyPointSize)
        let defaultIndex = steps.firstIndex(of: .standard)
        let walkUp = sequence(first: TranscriptScale.size11) { $0.larger }.map(\.bodyPointSize)
        let walkDown = sequence(first: TranscriptScale.size30) { $0.smaller }.map(\.bodyPointSize)

        // Assert
        #expect(sizes == [11, 12, 13, 15, 17, 21, 30])
        #expect(defaultIndex == 3)
        #expect(steps.count - 1 - (defaultIndex ?? 0) == defaultIndex)
        #expect(TranscriptScale.standard.bodyPointSize == 15)
        #expect(walkUp == sizes)
        #expect(walkDown == sizes.reversed())
        #expect(TranscriptScale.size30.larger == nil && TranscriptScale.size11.smaller == nil)
        #expect(TranscriptScale.size30.factor == 2)
        #expect(TranscriptScale.standard.factor == 1)
    }

    /// At the three sidebar sizes the "list" roles and the list metrics take 2.2's and 2.5's three values (15, 14 and
    /// 17 pt rows on 28, 24 and 32 pt pitches, Slack's 16 pt avatars with 14 and 20 pt beside them, 18, 16 and 20 pt
    /// count pills), every other role keeps its size, and the global default's 1, 2 and 3 name small, medium and large
    /// with medium for anything else.
    @Test func listFollowsTheSidebarSize() {
        // Arrange
        let sizes = ListSize.allCases

        // Act
        let rows = sizes.map { TextRole.listRow.style.pointSize(list: $0) }
        let pitches = sizes.map { FabricMetric.listRowPitch($0) }
        let avatars = sizes.map { FabricMetric.listRowAvatar($0) }
        let pills = sizes.map { FabricMetric.listCountPillHeight($0) }
        let fixedRoles = TextRole.allCases.filter { if case .list = $0.style.scaling { false } else { true } }
        let moved = fixedRoles.filter { role in sizes.contains { role.style.pointSize(list: $0) != role.style.pointSize } }

        // Assert
        #expect(rows == [14, 15, 17])
        #expect(pitches == [24, 28, 32])
        #expect(avatars == [14, 16, 20])
        #expect(pills == [16, 18, 20])
        #expect(moved.isEmpty, "\(moved)")
        #expect([1, 2, 3, 0, 7].map { ListSize(defaultSizeMode: $0) } == [.small, .medium, .large, .medium, .medium])
        #expect(ListSize(defaultSizeMode: nil) == .medium)
    }

    /// Every role's font is Lato in the role's own weight (Roboto Mono for code), at the role's size, with italic only
    /// where 2.2 allows it (principle 19): a role that falls back to SF Pro, or to another Lato weight, fails.
    @Test @MainActor func fontsAreLatoOrMonaco() {
        // Arrange
        let faces: [FontWeight: String] = [
            .regular: "Lato-Regular", .medium: "Lato-Medium", .semibold: "Lato-Semibold", .bold: "Lato-Bold", .heavy: "Lato-Heavy", .black: "Lato-Black",
        ]
        let italics: [FontWeight: String] = [.regular: "Lato-Italic", .bold: "Lato-BoldItalic"]

        // Act
        let fonts = TextRole.allCases.map { (role: $0, font: FabricFont.font($0)) }

        // Assert
        #expect(Typeface.registration.isComplete, "\(Typeface.registration)")
        for entry in fonts {
            let style = entry.role.style
            let expected: String? =
                switch (style.design, style.slant) {
                case (.monospaced, _): Typeface.monospacedName
                case (_, .italic): italics[style.weight]
                case (_, .upright): faces[style.weight]
                }
            #expect(entry.font.fontName == expected, "\(entry.role): \(entry.font.fontName)")
            #expect(entry.font.pointSize == style.pointSize, "\(entry.role)")
        }
        #expect(TextRole.allCases.filter { $0.style.slant == .italic }.map(\.rawValue).sorted() == ["decryptionPlaceholder", "messageEmote"])
    }

    /// Every system symbol of 2.8 exists on this Mac, and the four custom symbols load from FabricUI's
    /// `Symbols.xcassets` and are not system symbols.
    @Test @MainActor func everySymbolResolvesAndTheCustomSymbolsLoadFromTheCatalogue() {
        // Arrange
        let names = SymbolName.allCases

        // Act
        let missing = names.filter { FabricSymbol.image(SymbolUse($0, 17)) == nil }
        let customFromSystem = names.filter(\.isCustom).filter { NSImage(systemSymbolName: $0.rawValue, accessibilityDescription: nil) != nil }
        let customFromCatalogue = names.filter(\.isCustom).filter { name in
            SymbolCatalogue.bundle.flatMap { NSImage(symbolName: name.rawValue, bundle: $0, variableValue: 1) } != nil
        }

        // Assert
        #expect(missing.isEmpty, "\(missing)")
        #expect(customFromSystem.isEmpty, "\(customFromSystem)")
        #expect(customFromCatalogue.map(\.rawValue).sorted() == ["fabric.face.smiling", "fabric.face.smiling.badge.plus", "fabric.shield.dotted", "fabric.slash.square"])
    }

    /// A tab can silence its icon without changing the same symbol in the next window.
    @Test @MainActor func eachUseOwnsItsConfiguredSymbol() throws {
        // Arrange
        let use = SymbolUse(.arrowLeft, 18, .medium)
        let first = try #require(FabricSymbol.image(use))
        let original = first.accessibilityDescription
        let size = first.size

        // Act
        first.accessibilityDescription = "Previous item"
        first.isTemplate = false
        let second = try #require(FabricSymbol.image(use))
        let larger = try #require(FabricSymbol.image(SymbolUse(.arrowLeft, 32, .medium)))
        let hierarchical = try #require(FabricSymbol.image(SymbolUse(.arrowLeft, 18, .medium, rendering: .hierarchical)))

        // Assert
        #expect(second !== first)
        #expect(second.accessibilityDescription == original)
        #expect(second.isTemplate && !hierarchical.isTemplate)
        #expect(second.size == size)
        #expect(larger.size.width > size.width)
    }

    /// A symbol given its colour in the configuration keeps the size and weight its use asks for: an 18 pt arrow in a
    /// colour is as large as the 18 pt arrow, not the system's 13 pt one.
    @Test @MainActor func aColouredSymbolKeepsItsSize() throws {
        // Arrange
        let use = SymbolUse(.arrowLeft, 18, .medium)

        // Act
        let plain = try #require(FabricSymbol.image(use))
        let coloured = try #require(FabricSymbol.image(use, hierarchicalColour: .white))

        // Assert
        #expect(coloured.size == plain.size)
        #expect(coloured.size.width > 18)
    }
}

/// `Tests/FabricDesignTests/Fixtures/Theme-aubergine.json`, read by path.
enum ThemeFixture {
    /// The fixture's location.
    static let url = UITestRepository.root.appending(path: "Tests/FabricDesignTests/Fixtures/Theme-aubergine.json")

    /// The fixture decoded as a theme record.
    static func decoded() throws -> FabricTheme {
        try JSONDecoder().decode(FabricTheme.self, from: Data(contentsOf: url))
    }
}
