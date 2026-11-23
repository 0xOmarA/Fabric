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

    /// The same text and painter show the preview's fade and native link, then every line once opened.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func aLongBodyShowsACompactPreviewAndThenAllItsLines(appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let note = (1...16).map { "Field notes, line \($0)" }.joined(separator: "\n")
        let body = try Self.prepare(note)
        let fold = try #require(MessageBodyInk.Fold(fullHeight: body.size.height, lineHeight: 22))
        let compact = Sample(rows: [body], fold: fold)
        let full = Sample(rows: [body])

        // Act
        let preview = try #require(ComponentGallery.bitmap(size: CGSize(width: 320, height: fold.height + 20), appearance: appearance) { _ in compact })
        let expanded = try #require(ComponentGallery.bitmap(size: CGSize(width: 320, height: body.size.height + 20), appearance: appearance) { _ in full })

        // Assert
        try MessageGalleryPictures.save(preview, as: "long-message-folded-\(appearance)")
        try MessageGalleryPictures.save(expanded, as: "long-message-expanded-\(appearance)")
        #expect(fold.height == 242 && body.lines.count == 16)
        #expect(compact.disclosure?.accessibilityLabel() == "Show More" && compact.disclosure?.accessibilityRole() == .link)
        #expect(Double(expanded.pixelsHigh - preview.pixelsHigh) == (body.size.height - fold.height) * 2)
        #expect(MessageBodyInk.Fold(fullHeight: 242, lineHeight: 22) == nil)
    }

    /// Headings and jumbo emoji take their C41 sizes in the lines the component paints.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func formattedMessagesUseTheAuthoredHeadingAndEmojiSizes(appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let headings = try Self.prepare(RichContent.document(html: "<h1>Heading one</h1><h2>Heading two</h2><h3>Heading three</h3>"))
        let one = try Self.prepare("🎉")
        let three = try Self.prepare("🎉 🪁 🌿")
        let touching = try Self.prepare("🎉🪁🌿")
        let four = try Self.prepare("🎉 🪁 🌿 🌙")
        let mixed = try Self.prepare(RichContent.document(html: "<p>🎉 <img data-mx-emoticon src='mxc://example.org/tern' alt=':tern:'></p>"))
        let view = Sample(rows: [headings, one, three, four])

        // Act
        let bitmap = try #require(ComponentGallery.bitmap(size: CGSize(width: 320, height: 196), appearance: appearance) { _ in view })
        let headingFonts = headings.lines.compactMap(Self.firstFont)
        let emotes = mixed.decorations.filter { if case .inlineImage = $0.kind { true } else { false } }
        let spaces = try #require(three.lines.first.map(Self.width)) - (try #require(touching.lines.first.map(Self.width)))

        // Assert
        try MessageGalleryPictures.save(bitmap, as: "message-typography-\(appearance)")
        #expect(headingFonts.map(\.pointSize) == [18, 16, 15])
        #expect(headingFonts.allSatisfy { $0.fontName.hasSuffix("-Bold") })
        #expect(one.lines.first.flatMap(Self.firstFont)?.pointSize == 28 && one.size.height == 34)
        #expect(three.lines.first.flatMap(Self.firstFont)?.pointSize == 28 && three.size.height == 34)
        #expect(four.size.height < three.size.height)
        #expect(emotes.flatMap(\.rects).map(\.height) == [28] && mixed.size.height == 34)
        #expect(spaces > 0 && spaces < 2 * 28 * 0.4, "two spaces between jumbo emoji are text spaces, not emoji-face ems")
    }

    /// C-405: "(edited)" follows the last word in the quiet ink at its own size, on a line of its own after a code block,
    /// and after large emoji without making them small.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func anEditedMessageEndsWithAQuietMark(appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let mark = TrailingTextMark(text: "(edited)", pointSize: 12)
        let sentence = try Self.prepare(RichContent.document(plainBody: "Frozen on Friday."), mark: mark)
        let code = try Self.prepare(RichContent.document(html: "<pre><code>let gap = 8</code></pre>"), mark: mark)
        let emoji = try Self.prepare(RichContent.document(plainBody: "🎉"), mark: mark)
        let plain = try Self.prepare("Frozen on Friday.")
        let view = Sample(rows: [sentence, code, emoji])

        // Act
        let bitmap = try #require(ComponentGallery.bitmap(size: CGSize(width: 320, height: 150), appearance: appearance) { _ in view })
        let last = try #require(sentence.lines.last)
        let runs = try #require(CTLineGetGlyphRuns(last.line) as? [CTRun])
        let markFont = try #require(runs.last.flatMap { (CTRunGetAttributes($0) as NSDictionary)[kCTFontAttributeName] as? NSFont })

        // Assert
        try MessageGalleryPictures.save(bitmap, as: "message-edited-\(appearance)")
        #expect(sentence.text(in: sentence.fullRange) == "Frozen on Friday. (edited)")
        #expect(sentence.lines.count == plain.lines.count && sentence.size.height == plain.size.height)
        #expect(markFont.pointSize == 12)
        #expect(last.inkSegments.last?.role == .meta)
        #expect(code.text(in: code.fullRange).hasSuffix("\n(edited)") || code.lines.last.map { code.text(in: $0.range) } == "(edited)")
        #expect(emoji.lines.count == 1 && emoji.lines.first.flatMap(Self.firstFont)?.pointSize == 28)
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
        /// The body reservation shared with the compact form's link.
        let fold: MessageBodyInk.Fold?
        /// The actual link component displays the gallery's compact state.
        let disclosure: MessageBodyExpandButton?

        /// Keeps the sample's prepared rows as supplied.
        init(rows: [PreparedText], fold: MessageBodyInk.Fold? = nil) {
            self.rows = rows
            self.fold = fold
            disclosure = fold.map { _ in MessageBodyExpandButton() }
            super.init(frame: .zero)
            if let disclosure {
                disclosure.show("Show More", font: .systemFont(ofSize: 15)) { .linkColor }
                addSubview(disclosure)
            }
        }

        /// The gallery builds the sample in code.
        required init?(coder: NSCoder) { nil }

        /// Prepared text starts at the top of the column.
        override var isFlipped: Bool { true }

        /// The preview's native action sits under the clipped text.
        override func layout() {
            super.layout()
            if let fold, let disclosure {
                disclosure.frame = CGRect(x: 12, y: 10 + fold.textHeight, width: disclosure.intrinsicContentSize.width, height: fold.linkHeight)
            }
        }

        /// The production component paints each prepared line at its own baseline.
        override func draw(_ dirtyRect: CGRect) {
            guard let context = NSGraphicsContext.current?.cgContext else { return }
            NSColor.textBackgroundColor.setFill()
            bounds.fill()
            context.saveGState()
            context.translateBy(x: 0, y: 10)
            if let fold {
                MessageBodyInk.drawFolded(in: bounds, layout: fold, context: context) { paint(in: context) }
            } else {
                paint(in: context)
            }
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
