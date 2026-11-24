import AppKit
import FabricComponents
import Testing

/// Inline code paints the same chip inside the fragment measured by either text engine.
@MainActor
struct InlineCodeChipGalleryTests {
    /// Even when code wraps, the stroke stays inside each fragment and leaves the neighbouring caret clear.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func wrappedChipsKeepTheirStrokeInsideTheMeasuredFragments(appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let upper = CGRect(x: 8, y: 26, width: 44, height: 14)
        let lower = CGRect(x: 6, y: 5, width: 30, height: 14)
        let size = CGSize(width: 64, height: 44)
        let sample = InlineCodeChipSample(fragments: [(upper, "map("), (lower, "id)")])

        // Act
        let bitmap = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in
            let panel = MessageGalleryPictures.panel(CGRect(origin: .zero, size: size))
            panel.contentViewMargins = .zero
            sample.frame = panel.bounds
            panel.addSubview(sample)
            return panel
        })
        let image = try #require(bitmap.cgImage)
        let data = try #require(image.dataProvider?.data as Data?)
        try #require(image.bitsPerPixel == 32)
        let pixel = { (x: Int, y: Int) in
            let start = y * image.bytesPerRow + x * 4
            return data[start..<(start + 4)]
        }

        // Assert
        try MessageGalleryPictures.save(bitmap, as: "inline-code-chips-\(appearance)")
        for fragment in [upper, lower] {
            let y = image.height - Int(fragment.midY * 2)
            let left = Int(fragment.minX * 2)
            #expect(pixel(left - 1, y) == pixel(left - 3, y))
            #expect(pixel(left, y) != pixel(left - 1, y))
            let inside = Int(fragment.maxX * 2) - 5
            #expect(pixel(left, y) != pixel(inside, y))
        }
    }
}

/// Draws in the unflipped offscreen AppKit host with the production chip painter.
@MainActor
private final class InlineCodeChipSample: NSView {
    /// The rectangles reserved by the two line fragments and the code each holds.
    private let fragments: [(CGRect, String)]
    /// The code's font, made once: a monospaced system font made afresh inside every offscreen draw intermittently
    /// reaches CoreText without its attributes and ends the process (about once in a hundred renders).
    private static let codeFont = NSFont.monospacedSystemFont(ofSize: 9, weight: .regular)

    /// Makes a sample without any native text editing state.
    init(fragments: [(CGRect, String)]) {
        self.fragments = fragments
        super.init(frame: .zero)
    }

    /// The gallery builds views directly.
    required init?(coder: NSCoder) { nil }

    /// Colours each measured chip without drawing anything between the fragments.
    override func draw(_ dirtyRect: NSRect) {
        let font = Self.codeFont
        for (fragment, code) in fragments {
            InlineCodeChip.draw(in: fragment, border: 1, radius: 3, fill: .controlBackgroundColor, edge: .labelColor)
            let text = NSAttributedString(string: code, attributes: [.font: font, .foregroundColor: NSColor.labelColor])
            text.draw(at: CGPoint(x: fragment.minX + 4, y: fragment.midY - text.size().height / 2))
        }
    }
}
