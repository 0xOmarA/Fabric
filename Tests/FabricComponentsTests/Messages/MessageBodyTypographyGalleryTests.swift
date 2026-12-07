import AppKit
import CoreText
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

    /// The typographic width of a measured line.
    private static func width(_ line: PreparedLine) -> Double {
        CTLineGetBoundsWithOptions(line.line, []).width
    }

    /// The first font Core Text uses in a measured line.
    private static func firstFont(_ line: PreparedLine) -> NSFont? {
        guard let run = (CTLineGetGlyphRuns(line.line) as? [CTRun])?.first else { return nil }
        return (CTRunGetAttributes(run) as NSDictionary)[kCTFontAttributeName] as? NSFont
    }

    /// Shapes the sample at the gallery's column width through the production layout engine.
    private static func prepare(_ plain: String, style: StyleSheet = .standard) throws -> PreparedText {
        try prepare(RichContent.document(plainBody: plain), style: style)
    }

    /// Sends the rich source through the same prepared layout at the standard transcript size.
    private static func prepare(_ document: RichDocument, style: StyleSheet = .standard, mark: TrailingTextMark? = nil) throws -> PreparedText {
        TextLayoutEngine.preparedText(for: LayoutRequest(
            document: document, width: try LayoutWidth(points: 296), style: style,
            names: NoMentionNames(), details: .allCollapsed, trailingMark: mark))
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
            context.saveGState()
            context.translateBy(x: 0, y: 10)
            paint(in: context)
            context.restoreGState()
        }

        /// Each line retains the shaped baseline installed by the engine.
        private func paint(in context: CGContext) {
            var top: CGFloat = 0
            for row in rows {
                for line in row.lines {
                    let segments = line.inkSegments.map { segment in
                        MessageBodyInk.Segment(
                            start: segment.start,
                            colour: segment.role == .meta ? NSColor.secondaryLabelColor.cgColor : NSColor.labelColor.cgColor)
                    }
                    MessageBodyInk.draw(
                        line.line, baseline: CGPoint(x: 12 + line.origin.x, y: top + line.origin.y), segments: segments,
                        fallback: NSColor.labelColor.cgColor, bounds: bounds, in: context)
                }
                top += row.size.height
            }
        }
    }
}
