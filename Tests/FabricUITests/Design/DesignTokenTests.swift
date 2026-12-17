import AppKit
import FabricTextLayout
import FabricUI
import Foundation
import Testing

/// Checks theme colours, scalable type and symbol rendering.
@Suite
struct DesignTokenTests {
    /// Seven steps with body sizes 11, 12, 13, 15, 17, 21 and 30 pt, the default the fourth with three on either side,
    /// ⌘+ and ⌘− move one step and stop at the ends, and the top factor is exactly 2.0.
    @Test func transcriptScaleHasSevenStepsWithFifteenInTheMiddle() {
        let steps = TranscriptScale.allCases

        let sizes = steps.map(\.bodyPointSize)
        let defaultIndex = steps.firstIndex(of: .standard)
        let walkUp = sequence(first: TranscriptScale.size11) { $0.larger }.map(\.bodyPointSize)
        let walkDown = sequence(first: TranscriptScale.size30) { $0.smaller }.map(\.bodyPointSize)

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
        let sizes = ListSize.allCases

        let rows = sizes.map { TextRole.listRow.style.pointSize(list: $0) }
        let pitches = sizes.map { $0.rowPitch }
        let avatars = sizes.map { $0.avatarSide }
        let pills = sizes.map { $0.countPillHeight }
        let fixedRoles = TextRole.allCases.filter { if case .list = $0.style.scaling { false } else { true } }
        let moved = fixedRoles.filter { role in sizes.contains { role.style.pointSize(list: $0) != role.style.pointSize } }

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
        let faces: [LatoWeight: String] = [
            .regular: "Lato-Regular", .medium: "Lato-Medium", .semibold: "Lato-Semibold", .bold: "Lato-Bold", .heavy: "Lato-Heavy", .black: "Lato-Black",
        ]
        let italics: [LatoWeight: String] = [.regular: "Lato-Italic", .bold: "Lato-BoldItalic"]

        let fonts = TextRole.allCases.map { (role: $0, font: FabricFont.font($0)) }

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
        let names = SymbolName.allCases

        let missing = names.filter { FabricSymbol.image(SymbolUse($0, 17)) == nil }
        let customFromSystem = names.filter(\.isCustom).filter { NSImage(systemSymbolName: $0.rawValue, accessibilityDescription: nil) != nil }
        let customFromCatalogue = names.filter(\.isCustom).filter { name in
            SymbolCatalogue.bundle.flatMap { NSImage(symbolName: name.rawValue, bundle: $0, variableValue: 1) } != nil
        }

        #expect(missing.isEmpty, "\(missing)")
        #expect(customFromSystem.isEmpty, "\(customFromSystem)")
        #expect(customFromCatalogue.map(\.rawValue).sorted() == ["fabric.face.smiling", "fabric.face.smiling.badge.plus", "fabric.shield.dotted", "fabric.slash.square"])
    }

    /// A tab can silence its icon without changing the same symbol in the next window.
    @Test @MainActor func eachUseOwnsItsConfiguredSymbol() throws {
        let use = SymbolUse(.arrowLeft, 18, .medium)
        let first = try #require(FabricSymbol.image(use))
        let original = first.accessibilityDescription
        let size = first.size

        first.accessibilityDescription = "Previous item"
        first.isTemplate = false
        let second = try #require(FabricSymbol.image(use))
        let larger = try #require(FabricSymbol.image(SymbolUse(.arrowLeft, 32, .medium)))
        let hierarchical = try #require(FabricSymbol.image(SymbolUse(.arrowLeft, 18, .medium, rendering: .hierarchical)))

        #expect(second !== first)
        #expect(second.accessibilityDescription == original)
        #expect(second.isTemplate && !hierarchical.isTemplate)
        #expect(second.size == size)
        #expect(larger.size.width > size.width)
    }

    /// A symbol given its colour in the configuration keeps the size and weight its use asks for: an 18 pt arrow in a
    /// colour is as large as the 18 pt arrow, not the system's 13 pt one.
    @Test @MainActor func aColouredSymbolKeepsItsSize() throws {
        let use = SymbolUse(.arrowLeft, 18, .medium)

        let plain = try #require(FabricSymbol.image(use))
        let coloured = try #require(FabricSymbol.image(use, hierarchicalColour: .white))

        #expect(coloured.size == plain.size)
        #expect(coloured.size.width > 18)
    }
}
