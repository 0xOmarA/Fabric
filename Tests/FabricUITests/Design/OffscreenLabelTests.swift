import AppKit
import FabricUI
import Foundation
import Testing

/// What renders do to AppKit's labels before caching (DESIGN.md 5.4, "AppKit labels draw their text twice";
/// `OffscreenLabels`): a translucent role then composites once, as on screen, and the text lands where AppKit's fast
/// path puts it.
@MainActor
@Suite
struct OffscreenLabelTests {
    /// A render draws a label's translucent system colour once over the card: `secondaryLabelColor` and `labelColor`
    /// text in light and dark reads the colour composited once over `cardBackground` (within ΔE 2), not the denser
    /// colour of text drawn twice.
    @Test(arguments: [DesignAppearance.light, .dark], [SystemColour.secondaryLabel, .label])
    func translucentLabelTextCompositesOnceInARender(in appearance: DesignAppearance, colour: SystemColour) throws {
        // Arrange
        let card = FabricColor.resolved(.cardBackground, in: appearance)
        let probe = LabelProbe(appearance: appearance, size: CGSize(width: 200, height: 60))
        let field = NSTextField(labelWithString: "\u{2588}\u{2588}\u{2588}\u{2588}")
        field.font = NSFont.boldSystemFont(ofSize: 26)
        field.textColor = colour.color
        field.frame = CGRect(x: 10, y: 10, width: 180, height: 40)
        probe.sheet.addSubview(field)

        // Act
        let grid = try PixelGrid(GalleryRenderer.bitmap(of: probe.laidOut()))
        let pixel = grid[x: 40 * 2, y: 30 * 2]
        probe.close()

        // Assert
        let drawn = SRGBValue(red: pixel.red, green: pixel.green, blue: pixel.blue)
        let expected = FabricColor.components(of: colour.color, in: appearance).over(card)
        #expect(drawn.deltaE(to: expected) < 2, "drew #\(String(drawn.hex, radix: 16)), expected #\(String(expected.hex, radix: 16))")
    }

    /// The text a render draws once AppKit's label fast path is taken out lands where the fast path puts it: with an
    /// opaque colour, whose double drawing does not show, the ink of a one-line, a centred, a truncated and a wrapped
    /// label at its fitting width, and of a one-line label at its intrinsic width, covers the same pixels within one
    /// pixel either way, and exactly one fast path is taken out.
    @Test(arguments: LabelShape.allCases)
    func renderedLabelInkLandsWhereTheFastPathPutsIt(for shape: LabelShape) throws {
        // Arrange
        let ways = [false, true]

        // Act
        let inks = try ways.map { replaced in
            let probe = LabelProbe(appearance: .dark, size: CGSize(width: 260, height: 90))
            let field = shape.field()
            field.font = FabricFont.font(.messageBody)
            field.textColor = SRGBValue(hex: 0xFFFFFF).color
            let size = shape.fitsItsWords ? field.fittingSize : field.intrinsicContentSize
            field.frame = CGRect(x: 10, y: 10, width: min(size.width, 200), height: size.height)
            probe.sheet.addSubview(field)
            let sheet = probe.laidOut()
            let taken = replaced ? OffscreenLabels.prepareForCaching(sheet) : 0
            let rep = try GalleryRenderer.blankBitmap(size: sheet.bounds.size)
            sheet.cacheDisplay(in: sheet.bounds, to: rep)
            probe.close()
            return RenderedInk(taken: taken, box: try RenderedInk.box(in: PixelGrid(rep)))
        }

        // Assert
        let fastPath = inks[0].box, replaced = inks[1].box
        #expect(inks.map(\.taken) == [0, 1])
        #expect(fastPath.width > 0 && fastPath.height > 0, "\(shape): no ink")
        #expect(
            abs(fastPath.minX - replaced.minX) <= 1 && abs(fastPath.maxX - replaced.maxX) <= 1 && abs(fastPath.minY - replaced.minY) <= 1
                && abs(fastPath.maxY - replaced.maxY) <= 1, "\(shape): \(fastPath) vs \(replaced)")
    }
}

/// A borderless window, never shown, holding an opaque sheet in `cardBackground`, for label probes.
@MainActor
struct LabelProbe {
    /// The window.
    let window: NSWindow
    /// The sheet, the window's content view.
    let sheet: CardSheet

    /// A probe of `size` in `appearance`.
    init(appearance: DesignAppearance, size: CGSize) {
        sheet = CardSheet(frame: CGRect(origin: .zero, size: size))
        window = NSWindow(contentRect: sheet.frame, styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.appearance = appearance.appearance
        window.contentView = sheet
    }

    /// The sheet after layout.
    func laidOut() -> NSView {
        window.layoutIfNeeded()
        sheet.layoutSubtreeIfNeeded()
        return sheet
    }

    /// Closes the window.
    func close() {
        window.contentView = nil
        window.close()
    }
}

/// An opaque sheet in `cardBackground`, laid out top to bottom.
final class CardSheet: NSView {
    /// Top to bottom, as the gallery's sheets are.
    override var isFlipped: Bool {
        true
    }

    /// Fills the card colour.
    override func draw(_ dirtyRect: NSRect) {
        FabricColor.color(.cardBackground).setFill()
        dirtyRect.fill()
    }
}

/// One label of the fast-path probe: how it is made and the width it is given.
enum LabelShape: CaseIterable, Sendable {
    /// A one-line label at its fitting width.
    case oneLine
    /// A centred one-line label at its fitting width.
    case centred
    /// A label truncated at its tail, at its fitting width.
    case truncated
    /// A wrapping label 200 pt wide, at its fitting width.
    case wrapped
    /// A one-line label at its intrinsic width.
    case oneLineIntrinsic

    /// Words long enough to truncate and wrap.
    private static let words = "Bring the extra rope for the second pitch, and the small cams too."

    /// Whether the probe gives the field its fitting width (as Auto Layout and `sizeToFit` do) rather than its
    /// intrinsic width (as hand layouts do).
    var fitsItsWords: Bool {
        self != .oneLineIntrinsic
    }

    /// A new field for the label, before its font, colour and frame are set.
    @MainActor
    func field() -> NSTextField {
        switch self {
        case .oneLine, .oneLineIntrinsic:
            return NSTextField(labelWithString: "No Conversation Selected")
        case .centred:
            let field = NSTextField(labelWithString: "Messages you receive appear here.")
            field.alignment = .center
            return field
        case .truncated:
            let field = NSTextField(labelWithString: Self.words)
            field.lineBreakMode = .byTruncatingTail
            return field
        case .wrapped:
            let field = NSTextField(wrappingLabelWithString: Self.words)
            field.preferredMaxLayoutWidth = 200
            return field
        }
    }
}

/// What one drawing of a probe label left: how many fast paths were taken out first, and the ink's box in pixels.
struct RenderedInk {
    /// Fast paths `OffscreenLabels.prepareForCaching` took out before the drawing.
    let taken: Int
    /// The box of the drawn ink.
    let box: CGRect

    /// The pixel box of every pixel brighter than the dark card by more than a quarter, in pixels.
    static func box(in grid: PixelGrid) -> CGRect {
        var minX = Int.max, minY = Int.max, maxX = Int.min, maxY = Int.min
        for y in 0..<grid.height {
            for x in 0..<grid.width where grid[x: x, y: y].red > 0.4 {
                minX = min(minX, x)
                minY = min(minY, y)
                maxX = max(maxX, x)
                maxY = max(maxY, y)
            }
        }
        return maxX < minX ? .zero : CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }
}
