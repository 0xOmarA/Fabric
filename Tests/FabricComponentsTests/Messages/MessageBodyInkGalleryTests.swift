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

    /// C-409: a hidden spoiler's mask is opaque, so no glyph shows through a translucent mid-tone, and it stays darker
    /// than the white text it hides on a dark card.
    @Test func aHiddenSpoilerIsAnOpaqueMidToneMask() throws {
        // Arrange
        let plate = CGRect(x: 8, y: 8, width: 60, height: 22)
        let face = SpoilerSample(plate: plate)

        // Act
        let bitmap = try #require(ComponentGallery.bitmap(size: CGSize(width: 80, height: 40), appearance: .dark) { _ in face })
        let inside = (24..<52).flatMap { x in (22..<54).map { y in bitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) } }.compactMap { $0 }
        let brightness = inside.map(\.redComponent)

        // Assert
        try MessageGalleryPictures.save(bitmap, as: "message-spoiler-mask-dark")
        #expect(!inside.isEmpty && Set(brightness.map { Int(($0 * 255).rounded()) }).count == 1)
        #expect(brightness.allSatisfy { $0 > 0.1 && $0 < 0.5 })
    }

    /// White words on a dark card under the spoiler plate, as a message body draws them.
    private final class SpoilerSample: NSView {
        /// Where the mask lies.
        private let plate: CGRect

        /// A sample whose mask covers `plate`.
        init(plate: CGRect) {
            self.plate = plate
            super.init(frame: .zero)
        }

        /// Views are assembled in code.
        required init?(coder: NSCoder) { nil }

        /// The text engine coordinates start top-leading.
        override var isFlipped: Bool { true }

        /// The card, the words, then the mask over them.
        override func draw(_ dirtyRect: CGRect) {
            guard let context = NSGraphicsContext.current?.cgContext else { return }
            let card = NSColor(srgbRed: 0.1, green: 0.11, blue: 0.13, alpha: 1)
            card.setFill()
            bounds.fill()
            let font = NSFont.systemFont(ofSize: 15, weight: .bold)
            let colourFromContext = NSAttributedString.Key(kCTForegroundColorFromContextAttributeName as String)
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: "secret", attributes: [.font: font, colourFromContext: true]))
            MessageBodyInk.draw(line, baseline: CGPoint(x: 10, y: 24), segments: [], fallback: NSColor.white.cgColor, bounds: bounds, in: context)
            MessageBodyInk.Decoration.spoiler(surface: card).draw(in: plate, fill: NSColor(white: 1, alpha: 0.22))
        }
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
