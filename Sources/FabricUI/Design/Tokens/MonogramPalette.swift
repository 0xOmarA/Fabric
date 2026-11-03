internal import FabricPresentation

/// The eight monogram hues of DESIGN.md 2.6.11 (owner decision 21): each a top and a bottom stop at one OKLCH hue, the
/// top 0.035 lighter, the same in all four appearances so a person keeps one colour everywhere. Not a theme role: a
/// person's colour does not change with the theme.
nonisolated package enum MonogramPalette {
    /// One hue's two stops.
    package struct Hue: Sendable, Hashable {
        /// The hue's name in 2.6.11's table.
        package let name: String
        /// The gradient's top stop.
        package let top: SRGBValue
        /// The gradient's bottom stop.
        package let bottom: SRGBValue
    }

    /// The hues by index, `monogramHue0` to `monogramHue7`.
    package static let hues: [Hue] = [
        Hue(name: "blue", top: SRGBValue(hex: 0x1D79C1), bottom: SRGBValue(hex: 0x0A6EB5)),
        Hue(name: "violet", top: SRGBValue(hex: 0x8361CA), bottom: SRGBValue(hex: 0x7956BE)),
        Hue(name: "rose", top: SRGBValue(hex: 0xA85374), bottom: SRGBValue(hex: 0x9D486A)),
        Hue(name: "orange", top: SRGBValue(hex: 0xA55632), bottom: SRGBValue(hex: 0x994C27)),
        Hue(name: "green", top: SRGBValue(hex: 0x438218), bottom: SRGBValue(hex: 0x397804)),
        Hue(name: "teal", top: SRGBValue(hex: 0x2A797D), bottom: SRGBValue(hex: 0x1D6F73)),
        Hue(name: "ochre", top: SRGBValue(hex: 0x866E29), bottom: SRGBValue(hex: 0x7B641D)),
        Hue(name: "slate", top: SRGBValue(hex: 0x4C515D), bottom: SRGBValue(hex: 0x434853)),
    ]

    /// The hue of a Matrix ID, by C28's rule.
    package static func hue(for id: String) -> Hue {
        let index = MonogramHue.index(for: id)
        return hues.indices.contains(index) ? hues[index] : hues[0]
    }
}
