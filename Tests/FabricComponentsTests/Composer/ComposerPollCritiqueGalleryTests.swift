import AppKit
import FabricComponents
import Testing

/// The compact poll's independently scrolling choices in every display appearance.
@MainActor
struct ComposerPollCritiqueGalleryTests {
    /// Twenty measured choices keep a scrollable document inside the available card.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func maximumPollKeepsEveryChoiceAndBoundsTheViewport(appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let list = ComposerPollChoiceList()
        let host = NSView(frame: CGRect(x: 0, y: 0, width: 320, height: 165))
        host.addSubview(list)

        // Act
        let viewport = ComposerPollChoiceList.viewportHeight(fields: 20, target: 16, available: 200)
        let standardViewport = ComposerPollChoiceList.viewportHeight(fields: 20, target: 164.8, available: 400)
        list.place(width: 320, bandHeight: 43 + viewport, fields: 20)
        let bitmap = try #require(ComponentGallery.bitmap(size: host.frame.size, appearance: appearance) { _ in host })

        // Assert
        #expect(bitmap.pixelsHigh == 330)
        #expect(list.frame == CGRect(x: 0, y: 36, width: 320, height: 32))
        #expect(list.choices.frame.height == 754)
        #expect(standardViewport == 164)
        #expect(list.hasVerticalScroller)
    }

    /// An empty and a filled poll choice have the same line centre as their Remove target.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func pollChoiceCentresTheNativeTextAndPlaceholder(appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let choice = ComposerPollChoiceField(fill: .lightGray, focusInk: .controlAccentColor)
        choice.font = .systemFont(ofSize: 13)
        choice.textColor = .black
        choice.placeholderString = "Choice 1"
        let size = CGSize(width: 160, height: 32)

        // Act
        let empty = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in choice })
        let placeholder = choice.lineFrame
        choice.stringValue = "Wednesday"
        let filled = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in choice })

        let inkRows = (6..<(filled.pixelsHigh - 6)).filter { row in
            (20..<(filled.pixelsWide - 20)).contains { column in
                guard let pixel = filled.colorAt(x: column, y: row)?.usingColorSpace(.sRGB) else { return false }
                return pixel.alphaComponent > 0.95 && pixel.redComponent < 0.3 && pixel.greenComponent < 0.3 && pixel.blueComponent < 0.3
            }
        }

        // Assert
        let firstInk = try #require(inkRows.first)
        let lastInk = try #require(inkRows.last)
        #expect(abs((firstInk + lastInk) / 2 - filled.pixelsHigh / 2) <= 6)
        for row in [8, filled.pixelsHigh - 8] {
            let fill = try #require(filled.colorAt(x: filled.pixelsWide - 24, y: row)?.usingColorSpace(.sRGB))
            #expect(fill.alphaComponent > 0.95 && (0.55...0.8).contains(fill.redComponent))
        }
        #expect(empty.pixelsHigh == 64 && filled.pixelsHigh == 64)
        #expect(placeholder == choice.lineFrame)
        #expect(placeholder.minX == 8 && placeholder.maxX == 152)
        #expect(placeholder.midY == 16 && (14...21).contains(placeholder.height))
    }
}
