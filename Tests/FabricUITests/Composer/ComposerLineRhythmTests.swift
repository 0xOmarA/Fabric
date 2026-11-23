import AppKit
import FabricComponents
import FabricUI
import Testing

/// The composer's lines (DESIGN.md C55): 22 pt apart, the text in the middle of each, and the placeholder on the line the
/// typed text takes. A baseline offset on the text made TextKit 2 drop the fixed line height (lines fell 20.5 pt apart
/// against the box's 22 pt), so the text carries none and each paragraph keeps half its extra room above the glyphs
/// and half below as line spacing.
@MainActor
struct ComposerLineRhythmTests {
    /// Three typed lines lie 22 pt apart, and each line's capitals are drawn where a glyph box centred in its 22 pt line
    /// puts them.
    @Test func bodyLinesKeepThe22PointRhythmWithTheirTextInTheMiddle() throws {
        // Arrange
        let keyboard = ComposerKeyboard()
        defer { keyboard.close() }

        // Act
        keyboard.type("HHH\nHHH\nHHH")
        let bottoms = keyboard.view.lineBottoms(width: keyboard.view.bounds.width)
        let bands = Self.inkBands(try keyboard.pixels())
        let font = try #require(keyboard.view.storage?.fontAttributes(in: NSRange(location: 0, length: 1))[.font] as? NSFont)
        let box = font.ascender - font.descender
        let centred = (0..<3).map { line -> (top: CGFloat, bottom: CGFloat) in
            let top = CGFloat(line) * 22 + (22 - box) / 2
            return (top + font.ascender - font.capHeight, top + font.ascender)
        }

        // Assert
        #expect(bottoms == [22, 44, 66])
        #expect(bands.count == 3, "\(bands)")
        for (band, want) in zip(bands, centred) {
            #expect(abs(band.top - want.top) <= 0.75 && abs(band.bottom - want.bottom) <= 0.75, "ink \(band), centred capitals \(want)")
        }
    }

    /// The empty composer's placeholder draws its first capital on the line the same capital takes once typed.
    @Test func placeholderSitsOnTheTypedLine() throws {
        // Arrange
        let fixture = ComposerControllerFixture()
        let surface = ComposerSurfaceTests.surface(fixture)
        let placeholder = surface.placeholderField
        let resting = try #require(Self.inkBands(PixelGrid(GalleryRenderer.bitmap(of: placeholder)), firstLetterOnly: true).first)
        let restingTop = placeholder.convert(CGPoint(x: 0, y: resting.top), to: surface).y

        // Act
        let view = fixture.controller.textView
        view.insertText("M", replacementRange: NSRange(location: 0, length: 0))
        ComposerSurfaceTests.lay(surface)
        let typed = try #require(Self.inkBands(PixelGrid(GalleryRenderer.bitmap(of: view)), firstLetterOnly: true).first)
        let typedTop = view.convert(CGPoint(x: 0, y: typed.top), to: surface).y

        // Assert
        #expect(abs(restingTop - typedTop) <= 0.5 && abs(resting.height - typed.height) <= 0.5, "placeholder \(resting) at \(restingTop), typed \(typed) at \(typedTop)")
    }

    /// The rows of `grid` that hold ink, as bands in points from the top; with `firstLetterOnly`, only in the 8 pt of
    /// columns from the first inked one, the first letter.
    static func inkBands(_ grid: PixelGrid, firstLetterOnly: Bool = false) -> [(top: CGFloat, bottom: CGFloat, height: CGFloat)] {
        let scale = CGFloat(GalleryRenderer.scale)
        let inked = { (x: Int, y: Int) in grid[x: x, y: y].alpha > 0.25 }
        var columns = 0..<grid.width
        if firstLetterOnly, let first = columns.first(where: { x in (0..<grid.height).contains { inked(x, $0) } }) {
            columns = first..<min(grid.width, first + Int(8 * scale))
        }
        var bands: [(top: CGFloat, bottom: CGFloat, height: CGFloat)] = []
        var start: Int?
        for y in 0...grid.height {
            let ink = y < grid.height && columns.contains { inked($0, y) }
            if ink, start == nil { start = y }
            if !ink, let begun = start {
                bands.append((CGFloat(begun) / scale, CGFloat(y) / scale, CGFloat(y - begun) / scale))
                start = nil
            }
        }
        return bands
    }
}
