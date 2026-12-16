import enum FabricComponents.DefaultAvatarPalette
import enum FabricComponents.DefaultAvatarRenderer
import enum FabricComponents.MonogramHue
import AppKit
import FabricCore
import FabricPresentation
import FabricTestTime
import FabricUI
import Foundation
import Testing

/// Slack's default avatar for a person without a photo (DESIGN.md C28, 2.6.11, [D35]): Slack's 26 colour pairs, one
/// chosen from the user ID the same way in every process, and the person figure drawn as a vector that matches Slack's
/// own picture row by row.
@Suite
@MainActor
struct DefaultAvatarTests {
    /// The palette is Slack's 26 pairs in the order of its files `ava_0001` to `ava_0026`, background then figure.
    @Test func defaultAvatarPairsAreSlacks() {
        // Arrange
        let slack: [(UInt32, UInt32)] = [
            (0x0B4C8C, 0xF3F6F9), (0xF8F8F8, 0x1D9BD1), (0x1D9BD1, 0xF8F8F8), (0xECF8FC, 0x44BEDF), (0x44BEDF, 0xECF8FC),
            (0xF4FBF8, 0x2BAC76), (0x2BAC76, 0xF4FBF8), (0xF2F8F7, 0x007A5A), (0x007A5A, 0xF2F8F7), (0xFDF9EC, 0xF2C744),
            (0xF2C744, 0xFDF9EC), (0xFDF4EA, 0xE8912D), (0xE8912D, 0xFDF4EA), (0xFCEDEA, 0xDE4E2B), (0xDE4E2B, 0xFCEDEA),
            (0xFDF4F7, 0xE01E5A), (0xE01E5A, 0xFDF4F7), (0xF9F5FA, 0x8A2E99), (0x8A2E99, 0xF9F5FA), (0xF6F3F6, 0x4A154B),
            (0x4A154B, 0xF6F3F6), (0xF8F8F8, 0x1D1C1D), (0x1D1C1D, 0xF8F8F8), (0xF8F8F8, 0x868686), (0x868686, 0xF8F8F8),
            (0xEBFCFA, 0x0BD4C4),
        ]

        // Act
        let pairs = DefaultAvatarPalette.pairs

        // Assert
        #expect(pairs.map(\.number) == Array(1...26))
        #expect(pairs.map(\.background) == slack.map { $0.0 })
        #expect(pairs.map(\.figure) == slack.map { $0.1 })
    }

    /// A person's pair is a fixed function of the user ID's bytes (FNV-1a 64 scaled to 26 by its high word), never
    /// Swift's per-process seeded `Hasher`, so this table holds on every launch and Mac; the rule over eight colours is
    /// the plain hash's top three bits; over 26,000 seeded synthetic user IDs every pair gets 0.85 to 1.15 of the mean.
    @Test func defaultAvatarPairIsStableAcrossRuns() throws {
        // Arrange
        let vectors: [(String, Int)] = [
            ("@ava:example.org", 18), ("@ben:example.org", 2), ("@noor:example.org", 7), ("@élodie:example.net", 24),
            ("@zoe:example.org", 1), ("@matt:example.org", 26),
        ]
        var generator = SplitMix64(seed: 11)

        // Act
        let numbers = try vectors.map { try DefaultAvatarPalette.pair(for: UserId($0.0)).number }
        var counts = [Int](repeating: 0, count: DefaultAvatarPalette.pairs.count)
        for _ in 0..<26_000 {
            counts[MonogramHue.index(for: "@" + generator.localpart() + ":example.org", among: 26)] += 1
        }
        let eight = ["@ava:example.org", "!design:example.org", "@élodie:example.net"].map { MonogramHue.index(for: $0, among: 8) }

        // Assert
        #expect(numbers == vectors.map(\.1))
        #expect(eight == ["@ava:example.org", "!design:example.org", "@élodie:example.net"].map { Int(MonogramHue.fnv1a($0) >> 61) })
        #expect(counts.allSatisfy { Double($0) >= 850 && Double($0) <= 1150 }, "\(counts)")
    }

    /// Drawn at Slack's 512 px, the figure covers each measured row of Slack's `ava_0019` to within 1.5 px: the head's
    /// rows, its widest row (227.5 px at row 199), the gap under the chin, and the shoulders down to the bottom edge.
    /// Widths are read as coverage, each pixel counting by how far it lies from the background to the figure colour.
    @Test func defaultAvatarFigureMatchesSlacksPicture() throws {
        // Arrange
        let measured: [(row: Int, width: Double)] = [
            (60, 0), (100, 113.56), (130, 181.56), (160, 214.19), (199, 227.5), (240, 212.06), (280, 159), (310, 46.5), (325, 0),
            (344, 116.94), (360, 237.62), (400, 370.06), (440, 439.18), (480, 474.87), (505, 483.24),
        ]
        let pair = DefaultAvatarPalette.pairs[18]

        // Act
        let grid = try PixelGrid(drawing: DefaultAvatarRenderer.image(pair, side: 512), width: 512, height: 512)
        let widths = measured.map { Self.coverage(of: grid, row: $0.row, background: SRGBValue(hex: pair.background), figure: SRGBValue(hex: pair.figure)) }

        // Assert
        for (sample, width) in zip(measured, widths) {
            #expect(abs(width - sample.width) <= 1.5, "row \(sample.row): \(width) px, Slack's \(sample.width) px")
        }
    }

    /// An avatar showing a person without a photo draws Slack's default avatar in the pair of the user ID: the pair's
    /// background at the tile's side, its figure at the head's centre and on the shoulders, at 36 and 20 pt; a room's
    /// monogram keeps its letter tile.
    @Test func personAvatarShowsSlacksDefaultAvatar() throws {
        // Arrange
        let ava = try UserId("@ava:example.org")
        let pair = DefaultAvatarPalette.pair(for: ava)
        let sides: [CGFloat] = [36, 20]

        // Act
        let grids = try sides.map { side in
            let avatar = AvatarView(side: side, surface: .card)
            avatar.show(.defaultAvatar(userID: ava))
            return try PixelGrid(GalleryRenderer.bitmap(of: avatar))
        }

        // Assert
        for (side, grid) in zip(sides, grids) {
            let scale = CGFloat(grid.width) / side
            func colour(_ x: CGFloat, _ y: CGFloat) -> SRGBValue {
                grid[x: Int(x * scale), y: Int(y * scale)]
            }
            #expect(Self.near(colour(1.5, side / 2), SRGBValue(hex: pair.background)), "side \(side): \(colour(1.5, side / 2))")
            #expect(Self.near(colour(side / 2, side * 199.5 / 512), SRGBValue(hex: pair.figure)), "side \(side): \(colour(side / 2, side * 199.5 / 512))")
            #expect(Self.near(colour(side / 2, side * 0.9), SRGBValue(hex: pair.figure)), "side \(side): \(colour(side / 2, side * 0.9))")
            #expect(Self.near(colour(side / 2, side * 0.64), SRGBValue(hex: pair.background)), "side \(side): the gap under the chin")
        }
    }

    /// The figure's width in `row` of `grid`, each pixel counted by its share of the way from `background` to `figure`.
    static func coverage(of grid: PixelGrid, row: Int, background: SRGBValue, figure: SRGBValue) -> Double {
        let span = [figure.red - background.red, figure.green - background.green, figure.blue - background.blue]
        let length = span.reduce(0) { $0 + $1 * $1 }
        return (0..<grid.width).reduce(0.0) { total, x in
            let pixel = grid[x: x, y: row]
            let offset = [pixel.red - background.red, pixel.green - background.green, pixel.blue - background.blue]
            let share = zip(offset, span).reduce(0) { $0 + $1.0 * $1.1 } / length
            return total + Double(min(1, max(0, share)))
        }
    }

    /// Whether `a` is within 3 percent of `b` in every channel.
    static func near(_ a: SRGBValue, _ b: SRGBValue) -> Bool {
        max(abs(a.red - b.red), abs(a.green - b.green), abs(a.blue - b.blue)) <= 0.03
    }
}
