import AppKit
import CoreText
import FabricComponents
import Testing

/// The transcript's native painter respects the measured ink stretches of one shaped line.
@MainActor
struct MessageBodyInkGalleryTests {
    /// The first ink ends exactly where the second starts, with both sharing one shaped baseline.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func textStretchesHaveNoInkOutsideTheirReservedWidths(appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let face = Sample()
        let bounds = CGSize(width: 120, height: 42)

        // Act
        let bitmap = try #require(ComponentGallery.bitmap(size: bounds, appearance: appearance) { _ in face })
        let red = Self.columns(in: bitmap, red: true)
        let blue = Self.columns(in: bitmap, red: false)
        let boundary = Int((face.cut * 2).rounded())

        // Assert
        #expect(red.count > 12 && blue.count > 12)
        #expect(red.allSatisfy { $0 <= boundary })
        #expect(blue.allSatisfy { $0 >= boundary - 1 })
        try MessageGalleryPictures.save(bitmap, as: "message-body-ink-\(appearance)")
    }

    /// Painted columns with the high-saturation test ink.
    private static func columns(in bitmap: NSBitmapImageRep, red: Bool) -> [Int] {
        (0..<bitmap.pixelsWide).filter { x in
            (0..<bitmap.pixelsHigh).contains { y in
                guard let colour = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB), colour.alphaComponent > 0.6 else { return false }
                return red ? colour.redComponent > 0.8 && colour.blueComponent < 0.3 : colour.blueComponent > 0.8 && colour.redComponent < 0.3
            }
        }
    }

    /// Draws the same premeasured decoration and text ink path as a message body.
    private final class Sample: NSView {
        /// The baseline origin in the canvas.
        private static let baseline = CGPoint(x: 10, y: 28)
        /// The full Core Text line, including both colours' letters.
        private let line: CTLine
        /// The measured start of the second ink.
        private let start: CGFloat

        /// The absolute point where the colour changes.
        var cut: CGFloat { Self.baseline.x + start }

        /// A single measured line with two visible spans.
        init() {
            let font = NSFont.monospacedSystemFont(ofSize: 16, weight: .regular)
            let colourFromContext = NSAttributedString.Key(kCTForegroundColorFromContextAttributeName as String)
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: "WWWWMMMM", attributes: [.font: font, colourFromContext: true]))
            self.line = line
            start = CTLineGetOffsetForStringIndex(line, 4, nil)
            super.init(frame: .zero)
        }

        /// Views are assembled in code.
        required init?(coder: NSCoder) { nil }

        /// The text engine coordinates start top-leading.
        override var isFlipped: Bool { true }

        /// Paints the measured code block and gives each glyph its part's ink.
        override func draw(_ dirtyRect: CGRect) {
            guard let context = NSGraphicsContext.current?.cgContext else { return }
            MessageBodyInk.Decoration.codeBlock(edge: .gray).draw(in: CGRect(x: 5, y: 6, width: 110, height: 30), fill: .black)
            let slices: [MessageBodyInk.Segment] = [.init(start: 0, colour: NSColor.red.cgColor), .init(start: start, colour: NSColor.blue.cgColor)]
            MessageBodyInk.draw(line, baseline: Self.baseline, segments: slices, fallback: NSColor.white.cgColor, bounds: bounds, in: context)
        }
    }
}
