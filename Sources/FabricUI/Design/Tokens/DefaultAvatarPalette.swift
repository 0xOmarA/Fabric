package import FabricCore
internal import FabricPresentation

/// The colours of Slack's default avatar (DESIGN.md C28, 2.6.11, [D35]): Slack's 26 background and figure pairs, in the
/// order of its own pictures `ava_0001` to `ava_0026`, the same in all four appearances so a person keeps one colour
/// everywhere. Not a theme role: a person's colour does not change with the theme. Fabric draws the figure itself
/// (`DefaultAvatarRenderer`); Slack's files are never bundled.
nonisolated package enum DefaultAvatarPalette {
    /// One pair: the square's fill and the figure's.
    package struct Pair: Sendable, Hashable {
        /// Slack's file number, 1 to 26.
        package let number: Int
        /// The square's fill.
        package let background: SRGBValue
        /// The figure's fill.
        package let figure: SRGBValue
    }

    /// The 26 pairs by index; index `n` is Slack's `ava_00(n + 1)`.
    package static let pairs: [Pair] = slackPairs.enumerated().map { index, pair in
        Pair(number: index + 1, background: SRGBValue(hex: pair.background), figure: SRGBValue(hex: pair.figure))
    }

    /// Slack's pairs as it lists them, background then figure.
    private static let slackPairs: [(background: UInt32, figure: UInt32)] = [
        (0x0B4C8C, 0xF3F6F9), (0xF8F8F8, 0x1D9BD1), (0x1D9BD1, 0xF8F8F8), (0xECF8FC, 0x44BEDF), (0x44BEDF, 0xECF8FC),
        (0xF4FBF8, 0x2BAC76), (0x2BAC76, 0xF4FBF8), (0xF2F8F7, 0x007A5A), (0x007A5A, 0xF2F8F7), (0xFDF9EC, 0xF2C744),
        (0xF2C744, 0xFDF9EC), (0xFDF4EA, 0xE8912D), (0xE8912D, 0xFDF4EA), (0xFCEDEA, 0xDE4E2B), (0xDE4E2B, 0xFCEDEA),
        (0xFDF4F7, 0xE01E5A), (0xE01E5A, 0xFDF4F7), (0xF9F5FA, 0x8A2E99), (0x8A2E99, 0xF9F5FA), (0xF6F3F6, 0x4A154B),
        (0x4A154B, 0xF6F3F6), (0xF8F8F8, 0x1D1C1D), (0x1D1C1D, 0xF8F8F8), (0xF8F8F8, 0x868686), (0x868686, 0xF8F8F8),
        (0xEBFCFA, 0x0BD4C4),
    ]

    /// The pair of a person's Matrix user ID: the ID's FNV-1a hash scaled to 26 (`MonogramHue.index(for:among:)`), so
    /// the same person has the same pair on every launch, Mac and account.
    package static func pair(for userID: UserId) -> Pair {
        pairs[MonogramHue.index(for: userID.rawValue, among: pairs.count)]
    }
}
