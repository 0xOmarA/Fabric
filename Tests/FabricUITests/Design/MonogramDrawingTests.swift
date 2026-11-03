import AppKit
import FabricUI
import Foundation
import Testing

/// How `MonogramRenderer` draws a monogram's face (DESIGN.md C28, 2.2 `monogram`): the initials at 0.4 of the side
/// for two and 0.5 for one, with the cap height's middle on the tile's middle; an emoji at 0.55 of the side; the
/// `person.fill` figure at 70 percent with its lowest ink on the tile's bottom edge. Each monogram is drawn at four
/// pixels per point and compared with the same tile drawn with no face, so the face's ink is every pixel that differs.
@Suite
@MainActor
struct MonogramDrawingTests {
    /// Two initials draw capitals as tall as the cap height of Semibold at 0.4 of the side and one initial at 0.5, at
    /// 72 and 40 pt, each with the capitals' middle on the tile's middle and centred across it ("HI" and "H" have flat
    /// tops and bottoms, so their ink is exactly the cap height).
    @Test func monogramFaceDrawsTheInitialsAtTheirShareOfTheSideOnTheCapHeight() throws {
        // Arrange
        let cases: [(face: String, side: CGFloat, share: CGFloat)] = [("HI", 72, 0.4), ("HI", 40, 0.4), ("H", 72, 0.5), ("H", 40, 0.5)]

        // Act
        let inks = try cases.map { try MonogramInk.face(.initials($0.face), side: $0.side) }

        // Assert
        for (sample, ink) in zip(cases, inks) {
            let capHeight = NSFont.systemFont(ofSize: sample.side * sample.share, weight: .semibold).capHeight
            #expect(abs(ink.height - capHeight) <= 0.5, "\(sample.face) at \(sample.side): ink \(ink), cap height \(capHeight)")
            #expect(abs(ink.midY - sample.side / 2) <= 0.5, "\(sample.face) at \(sample.side): ink \(ink)")
            #expect(abs(ink.midX - sample.side / 2) <= 1, "\(sample.face) at \(sample.side): ink \(ink)")
        }
    }

    /// An emoji draws as wide as the same emoji set alone at 0.55 of the side, centred across the tile, at 72 and 40 pt.
    @Test func monogramFaceDrawsAnEmojiAtFiftyFivePercentOfTheSide() throws {
        // Arrange
        let sides: [CGFloat] = [72, 40]
        let references = try sides.map { try MonogramInk.alone("🌿", size: $0 * 0.55) }

        // Act
        let inks = try sides.map { try MonogramInk.face(.emoji("🌿"), side: $0) }

        // Assert
        for (side, (ink, reference)) in zip(sides, zip(inks, references)) {
            #expect(abs(ink.width - reference.width) <= 1, "at \(side): ink \(ink), the emoji alone \(reference)")
            #expect(abs(ink.midX - side / 2) <= 1, "at \(side): ink \(ink)")
        }
    }

    /// The fallback figure draws `person.fill` at 70 percent of the side: its lowest ink lies on the tile's bottom edge,
    /// its ink rises from there by the height of the symbol's own ink at that size (within 4 percent of the side: the
    /// tile's continuous corners clip the shoulders' last rows, and the ink is read against the hue's gradient; 60
    /// percent would be 14 percent shorter), and its head is centred across the tile, at 72 and 40 pt.
    @Test func monogramFaceDrawsTheFigureAtSeventyPercentStandingOnTheBottomEdge() throws {
        // Arrange
        let sides: [CGFloat] = [72, 40]
        let references = try sides.map { try MonogramInk.symbolAlone(size: $0 * 0.7) }

        // Act
        let inks = try sides.map { try MonogramInk.face(.personFigure, side: $0) }

        // Assert
        for (side, (ink, reference)) in zip(sides, zip(inks, references)) {
            #expect(abs(ink.maxY - side) <= 0.75, "at \(side): ink \(ink)")
            #expect(abs(ink.height - reference.height) <= 0.04 * side, "at \(side): ink \(ink), the symbol alone \(reference)")
            #expect(abs(ink.topMidX - side / 2) <= 1, "at \(side): ink \(ink)")
        }
    }
}

/// The ink of a drawn face in points from the tile's top leading corner.
@MainActor
struct MonogramInk: CustomStringConvertible {
    /// The leftmost inked column's left edge.
    let minX: CGFloat
    /// The rightmost inked column's right edge.
    let maxX: CGFloat
    /// The top inked row's top edge.
    let minY: CGFloat
    /// The bottom inked row's bottom edge.
    let maxY: CGFloat
    /// The middle of the inked columns of the top inked row: the head's middle for the figure.
    let topMidX: CGFloat

    /// The width.
    var width: CGFloat { maxX - minX }
    /// The height.
    var height: CGFloat { maxY - minY }
    /// The horizontal middle.
    var midX: CGFloat { (minX + maxX) / 2 }
    /// The vertical middle.
    var midY: CGFloat { (minY + maxY) / 2 }

    /// One line for a failure message.
    var description: String {
        "x \(minX)...\(maxX), y \(minY)...\(maxY)"
    }

    /// Pixels per point of every drawing here.
    static let scale = 4

    /// The ink of `face` on the first hue at `side`: the pixels where the monogram differs from the same tile drawn
    /// with no face by more than a quarter in any channel.
    static func face(_ face: MonogramFace, side: CGFloat) throws -> MonogramInk {
        let hue = MonogramPalette.hues[0]
        let pixels = Int(side) * scale
        let drawn = try PixelGrid(drawing: MonogramRenderer.image(face, hue: hue, side: side), width: pixels, height: pixels)
        let bare = try PixelGrid(drawing: MonogramRenderer.image(.initials(""), hue: hue, side: side), width: pixels, height: pixels)
        return try bounds(width: pixels, height: pixels) { x, y in
            let a = drawn[x: x, y: y], b = bare[x: x, y: y]
            return max(abs(a.red - b.red), abs(a.green - b.green), abs(a.blue - b.blue)) > 0.25
        }
    }

    /// The ink of `text` set alone in the system font at `size` on a transparent square twice as wide.
    static func alone(_ text: String, size: CGFloat) throws -> MonogramInk {
        let side = (size * 2).rounded(.up)
        let image = NSImage(size: CGSize(width: side, height: side), flipped: false) { _ in
            NSAttributedString(string: text, attributes: [.font: NSFont.systemFont(ofSize: size)]).draw(at: CGPoint(x: size / 2, y: size / 2))
            return true
        }
        return try transparentInk(of: image, pointsWide: side, pointsHigh: side)
    }

    /// The ink of `person.fill` alone at `size`.
    static func symbolAlone(size: CGFloat) throws -> MonogramInk {
        guard let image = FabricSymbol.image(SymbolUse(.personFill, size)) else {
            throw PixelGridError.unreadable
        }
        return try transparentInk(of: image, pointsWide: image.size.width, pointsHigh: image.size.height)
    }

    /// The ink of `image` drawn on transparent pixels: every pixel more than a quarter opaque.
    private static func transparentInk(of image: NSImage, pointsWide: CGFloat, pointsHigh: CGFloat) throws -> MonogramInk {
        let width = Int((pointsWide * CGFloat(scale)).rounded(.up)), height = Int((pointsHigh * CGFloat(scale)).rounded(.up))
        let grid = try PixelGrid(drawing: image, width: width, height: height)
        return try bounds(width: width, height: height) { x, y in grid[x: x, y: y].alpha > 0.25 }
    }

    /// The bounds of the pixels `inked` accepts, in points.
    private static func bounds(width: Int, height: Int, inked: (Int, Int) -> Bool) throws -> MonogramInk {
        var minX = Int.max, maxX = Int.min, minY = Int.max, maxY = Int.min
        var topRow: [Int] = []
        for y in 0..<height {
            for x in 0..<width where inked(x, y) {
                minX = min(minX, x)
                maxX = max(maxX, x)
                if y < minY {
                    topRow = []
                }
                minY = min(minY, y)
                maxY = max(maxY, y)
                if y == minY {
                    topRow.append(x)
                }
            }
        }
        guard let first = topRow.first, let last = topRow.last else {
            throw PixelGridError.unreadable
        }
        let points = CGFloat(scale)
        return MonogramInk(
            minX: CGFloat(minX) / points, maxX: CGFloat(maxX + 1) / points, minY: CGFloat(minY) / points, maxY: CGFloat(maxY + 1) / points,
            topMidX: CGFloat(first + last + 1) / 2 / points)
    }
}
