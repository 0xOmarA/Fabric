import AppKit
import FabricComponents
import FabricRichText
import FabricTextLayout
import Testing

/// Draws the real prepared rich text using the transcript's shared body painter.
@MainActor
struct MessageBodyTypographyGalleryTests {
    /// The action's name and sentence share the italic face and a regular-height line.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func actionTextHasANameAndKeepsItsLineHeight(appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let action = StyleSheet.standard.withBody(BodyTypography(pointSize: 15, lineHeight: 22, italic: true))
        let ordinary = try Self.prepare("Thanks for the warm welcome.")
        let emote = try Self.prepare("Tern waves to the room.", style: action)
        let view = Sample(rows: [ordinary, emote])

        // Act
        let bitmap = try #require(ComponentGallery.bitmap(size: CGSize(width: 320, height: 64), appearance: appearance) { _ in view })

        // Assert
        try MessageGalleryPictures.save(bitmap, as: "message-emote-\(appearance)")
        #expect(emote.lines.count == 1 && emote.size.height == 22)
        #expect(emote.text(in: emote.fullRange).hasPrefix("Tern "))
    }

    /// Shapes the sample at the gallery's column width through the production layout engine.
    private static func prepare(_ plain: String, style: StyleSheet = .standard) throws -> PreparedText {
        TextLayoutEngine.preparedText(for: LayoutRequest(
            document: RichContent.document(plainBody: plain), width: try LayoutWidth(points: 296), style: style,
            names: NoMentionNames(), details: .allCollapsed))
    }

    /// Paints the laid-out rows in a transcript-colored canvas.
    private final class Sample: NSView {
        /// Rows arrive with their own native baseline offsets and measured heights.
        let rows: [PreparedText]

        /// Keeps the sample's prepared rows as supplied.
        init(rows: [PreparedText]) {
            self.rows = rows
            super.init(frame: .zero)
        }

        /// The gallery builds the sample in code.
        required init?(coder: NSCoder) { nil }

        /// Prepared text starts at the top of the column.
        override var isFlipped: Bool { true }

        /// The production component paints each prepared line at its own baseline.
        override func draw(_ dirtyRect: CGRect) {
            guard let context = NSGraphicsContext.current?.cgContext else { return }
            NSColor.textBackgroundColor.setFill()
            bounds.fill()
            var top: CGFloat = 10
            for row in rows {
                for line in row.lines {
                    MessageBodyInk.draw(
                        line.line, baseline: CGPoint(x: 12 + line.origin.x, y: top + line.origin.y), segments: [],
                        fallback: NSColor.labelColor.cgColor, bounds: bounds, in: context)
                }
                top += row.size.height
            }
        }
    }
}
