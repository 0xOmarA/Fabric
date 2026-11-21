import AppKit
import FabricComponents
import Testing

/// The two actual reply placements share the authored context lane and quote rule.
@MainActor
struct MessageReplyInkGalleryTests {
    /// The one-line quote gives its rule, status symbol and readable text distinct mirrored frames.
    @Test(arguments: ComponentGalleryAppearance.allCases, [false, true])
    func theQuoteRuleAndOptionalSymbolLeaveTheWholeTextLane(appearance: ComponentGalleryAppearance, mirrored: Bool) throws {
        // Arrange
        let size = CGSize(width: 180, height: 24)
        let direction: NSUserInterfaceLayoutDirection = mirrored ? .rightToLeft : .leftToRight
        let bounds = CGRect(origin: .zero, size: size)
        let icon = NSImage(size: CGSize(width: 11, height: 11))
        let quote = MessageReplyInk.Quote(
            line: "The original is loading.", font: .systemFont(ofSize: 13), state: true, ink: .labelColor, rule: .red, image: icon)
        let ordinary = MessageReplyInk.Quote(
            line: "Original text", font: .systemFont(ofSize: 13), state: false, ink: .labelColor, rule: .red, image: nil)
        let renderer = QuoteSample(quote, direction: direction)

        // Act
        let frames = quote.measure(in: bounds, direction: direction)
        let ordinaryFrames = ordinary.measure(in: bounds, direction: direction)
        let bitmap = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in
            let host = NSView(frame: bounds)
            host.addSubview(MessageGalleryPictures.panel(bounds))
            renderer.frame = bounds
            host.addSubview(renderer)
            return host
        })
        let painted = try DatePillTests.pixel(in: bitmap, x: mirrored ? 356 : 4, y: 24)
        try MessageGalleryPictures.save(bitmap, as: "reply-quote-\(appearance)-\(mirrored)")

        // Assert
        #expect(frames.rule == CGRect(x: mirrored ? 176 : 0, y: 0, width: 4, height: 24))
        #expect(frames.symbol == CGRect(x: mirrored ? 157 : 12, y: 6.5, width: 11, height: 11))
        #expect(frames.sentence.minX == (mirrored ? 0 : 27) && frames.sentence.width == 153)
        #expect(ordinaryFrames.symbol == nil && ordinaryFrames.sentence.width == 168)
        #expect(painted.first == 255 && painted.dropFirst(1).first == 0)
    }

    /// The context's text starts after its arrow lane even when the original has no known sender yet.
    @Test func theReplyContextMeasuresItsArrowAndQuietWordsTogether() {
        // Arrange
        let font = NSFont.systemFont(ofSize: 12.5)
        let words = "replied to this message"
        let text = NSAttributedString(string: words, attributes: [.font: font])

        // Act
        let context = MessageReplyInk.Context(text: words, name: nil, font: font, emphasis: font, main: .labelColor, secondary: .secondaryLabelColor)

        // Assert
        #expect(context.fittingWidth == ceil(17 + text.size().width))
    }

    /// Mounts the actual quote painter in a flipped native gallery face.
    private final class QuoteSample: NSView {
        /// The quoted words and paints.
        private let quote: MessageReplyInk.Quote
        /// The fixture's writing direction.
        private let direction: NSUserInterfaceLayoutDirection

        /// A native gallery face.
        init(_ quote: MessageReplyInk.Quote, direction: NSUserInterfaceLayoutDirection) {
            self.quote = quote
            self.direction = direction
            super.init(frame: .zero)
        }

        /// Views are assembled in code.
        required init?(coder: NSCoder) { nil }

        /// Rows draw from the top-leading corner.
        override var isFlipped: Bool { true }

        /// Paints from the current measured bounds.
        override func draw(_ dirtyRect: CGRect) { quote.draw(in: bounds, direction: direction) }
    }
}
