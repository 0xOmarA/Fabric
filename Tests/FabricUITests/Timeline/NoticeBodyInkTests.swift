import AppKit
import FabricCore
import FabricRichText
import FabricSync
import FabricTextLayout
import FabricUI
import Testing

@testable import FabricPresentation

/// A notice uses its own body role without changing the runs with styles of their own.
@MainActor
struct NoticeBodyInkTests {
    /// Plain words immediately on both sides of the styled runs.
    private static let plain = ["BEFORE", "AFTERCODE", "AFTERLINK", "AFTERPILL", "AFTERROOM"]
    /// The rich segments with their own ink.
    private static let styled: [(String, ColourRole)] = [("CODE", .inlineCodeText), ("WEB", .link), ("@Reader", .mentionOtherText), ("@room", .bodyText)]

    /// The initial paint and the repaint of the very same prepared rows both use the effective appearance.
    @Test(arguments: [DesignAppearance.light, .dark])
    func noticeDrawsItsInkAndKeepsInlineStyles(_ first: DesignAppearance) throws {
        // Arrange
        let second: DesignAppearance = first == .light ? .dark : .light
        let fixture = try Self.rows(in: first)
        let theme = Self.alternateTheme

        // Act
        let initial = try fixture.render(in: first, theme: .aubergine)
        let switched = try fixture.render(in: second, theme: .aubergine)
        let recoloured = try fixture.render(in: second, theme: theme)

        // Assert
        for (image, appearance, palette) in [(initial, first, FabricTheme.aubergine), (switched, second, .aubergine), (recoloured, second, theme)] {
            for word in Self.plain {
                try image.notice.expectInk(.metaText, on: word, in: appearance, theme: palette)
                try image.normal.expectInk(.bodyText, on: word, in: appearance, theme: palette)
            }
            for (word, role) in Self.styled {
                try image.notice.expectInk(role, on: word, in: appearance, theme: palette)
                try image.normal.expectInk(role, on: word, in: appearance, theme: palette)
            }
            let emoji = try image.notice.pixels(of: "🌈")
            #expect(emoji.contains { $0.last == 255 })
            #expect(emoji == (try image.normal.pixels(of: "🌈")))
        }
        let noticeFonts = fixture.notice.prepared.lines.map(InlineCodeMessageTextTests.visibleFonts(in:))
        let normalFonts = fixture.normal.prepared.lines.map(InlineCodeMessageTextTests.visibleFonts(in:))
        #expect(noticeFonts == normalFonts)
        #expect(noticeFonts.flatMap { $0.values }.contains(.init(FabricFont.font(.inlineCode))))
        #expect(noticeFonts.flatMap { $0.values }.contains(.init(FabricFont.font(.messageNotice))))
    }

    /// A theme that changes the notice, leaves ordinary ink alone and also changes the link.
    private static var alternateTheme: FabricTheme {
        var theme = FabricTheme.aubergine
        theme.content = [ColourRole.metaText.rawValue: colours(from: .link), ColourRole.link.rawValue: colours(from: .inlineCodeText)]
        return theme
    }

    /// Two palette entries for an imported theme. Increased contrast keeps the built-in values.
    private static func colours(from role: ColourRole) -> AppearanceValues<ThemeColour?> {
        let light = ThemeColour(value: FabricColor.resolved(role, in: .light, theme: .aubergine))
        let dark = ThemeColour(value: FabricColor.resolved(role, in: .dark, theme: .aubergine))
        return AppearanceValues(light, dark, nil, nil)
    }

    /// Builds the same document as an ordinary message and a notice, each through the timeline layout and row view.
    private static func rows(in appearance: DesignAppearance) throws -> NoticeRows {
        let layout = TimelineTextLayout(
            heights: HeightCache(), prepared: PreparedTextCache(), style: .transcript(textSize: .standard, appearance: appearance.isDark ? .dark : .light))
        let user = try UserId("@reader:example.org")
        layout.names.learn(people: [user: UserText("Reader")])
        let parsed = RichContent.document(
            html: """
            BEFORE <code>CODE</code> AFTERCODE <a href="https://example.org">WEB</a> AFTERLINK \
            <a href="https://matrix.to/#/@reader:example.org">Reader</a> AFTERPILL
            """)
        guard case .paragraph(let inlines)? = parsed.blocks.first else {
            throw NoticeFixtureFailure.missingParagraph
        }
        let document = RichDocument(blocks: [.paragraph(inlines + [.text(UserText(" ")), .mention(.roomNotification, []), .text(UserText(" AFTERROOM 🌈"))])])
        let key = TimelineKey(account: ListsStore.account, room: try RoomId("!notices:example.org"), thread: .main)
        return try NoticeRows(
            notice: row("$notice", style: .notice, document: document, layout: layout, key: key),
            normal: row("$normal", style: .text, document: document, layout: layout, key: key))
    }

    /// The prepared body and its real row view, which sets the body's drawing role.
    private static func row(_ id: String, style: MessageStyle, document: RichDocument, layout: TimelineTextLayout, key: TimelineKey) throws -> NoticeRow {
        let event = try EventId(id)
        let header = EventHeader(
            event: event, sender: try UserId("@sender:example.org"), senderLabel: .named(UserText("Sender")), authorship: .others,
            timestamp: ServerInstant(milliseconds: 1_700_000_000_000), time: "9:00 AM", edit: .unedited, reactions: [], thread: .none,
            authenticity: .notEncrypted)
        let message = MessageItem(
            header: header, style: style, document: document, mentions: DocumentMentions(users: [], room: .absent), reply: .none, mentionsOfYou: .unmentioned)
        let item = TimelineItem(id: .item(.event(event)), content: .message(message))
        let rowWidth: CGFloat = 800
        let textWidth = TimelineRowMetrics.textWidth(inTableOf: rowWidth)
        let width = try LayoutWidth(points: Double(textWidth))
        let row = try #require(layout.textRow(for: item, width: width))
        let height = layout.prepareNow(row, in: key)
        let prepared = try #require(layout.preparedText(of: item, in: key, width: width))
        let view = TimelineRowView(frame: CGRect(x: 0, y: 0, width: rowWidth, height: TimelineRowMetrics.height(of: item, textHeight: height, textWidth: textWidth)))
        view.configure(
            TimelineRowConfiguration(item: item, prepared: prepared, textHeight: height, image: nil, context: TranscriptRowTests.context(), handler: SendingRowHandler()))
        view.layoutSubtreeIfNeeded()
        return NoticeRow(view: view, prepared: prepared)
    }
}

/// The two rows kept across an appearance change.
@MainActor
private struct NoticeRows {
    /// The notice row.
    let notice: NoticeRow
    /// The ordinary row with the same words.
    let normal: NoticeRow

    /// Both rasterized bodies in the requested appearance.
    func render(in appearance: DesignAppearance, theme: FabricTheme) throws -> (notice: NoticeRaster, normal: NoticeRaster) {
        try FabricTheme.$bound.withValue(theme) {
            try (notice.render(in: appearance), normal.render(in: appearance))
        }
    }
}

/// One configured view and its prepared glyphs.
@MainActor
private struct NoticeRow {
    /// The configured row, which keeps the body view alive.
    let view: TimelineRowView
    /// The glyphs and their source ranges.
    let prepared: PreparedText

    /// Calls the body's real draw method in a fixed-scale sRGB bitmap, independent of the display's colour profile.
    func render(in appearance: DesignAppearance) throws -> NoticeRaster {
        let body = view.textView
        body.appearance = appearance.appearance
        let bounds = body.bounds
        let scale = CGFloat(GalleryRenderer.scale)
        let width = Int(ceil(bounds.width * scale))
        let height = Int(ceil(bounds.height * scale))
        let context = try #require(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: SRGBValue.colourSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: scale, y: -scale)
        context.translateBy(x: -bounds.minX, y: -bounds.minY)
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
        appearance.appearance.performAsCurrentDrawingAppearance {
            body.draw(bounds)
        }
        let bitmap = NSBitmapImageRep(cgImage: try #require(context.makeImage()))
        return NoticeRaster(bitmap: bitmap, bounds: bounds, prepared: prepared)
    }
}

/// An offscreen rendering with a map from words to their glyph pixels.
@MainActor
private struct NoticeRaster {
    /// Pixels of the text view alone.
    let bitmap: NSBitmapImageRep
    /// The view's bounds, including the text overhang.
    let bounds: CGRect
    /// The prepared text whose selections locate the words.
    let prepared: PreparedText

    /// The sRGB pixels inside the word's selection rectangles.
    func pixels(of word: String) throws -> [[Int]] {
        let source = (prepared.attributedString.string as NSString).range(of: word, options: .literal)
        try #require(source.location != NSNotFound, "missing \(word) in \(prepared.attributedString.string)")
        let rects = prepared.selectionRects(for: prepared.snapped(source.location..<NSMaxRange(source)))
        try #require(!rects.isEmpty, "no glyphs for \(word)")
        let scale = CGFloat(GalleryRenderer.scale)
        return rects.flatMap { rect in
            let frame = rect.cgRect.offsetBy(dx: -bounds.minX, dy: -bounds.minY)
            let xs = max(Int(ceil(frame.minX * scale)), 0)..<min(Int(frame.maxX * scale), bitmap.pixelsWide)
            let ys = max(Int(ceil(frame.minY * scale)), 0)..<min(Int(frame.maxY * scale), bitmap.pixelsHigh)
            return ys.flatMap { y in
                xs.compactMap { x -> [Int]? in
                    guard let pixel = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { return nil }
                    return [pixel.redComponent, pixel.greenComponent, pixel.blueComponent, pixel.alphaComponent].map { Int(($0 * 255).rounded()) }
                }
            }
        }
    }

    /// Requires opaque glyph pixels close to the design role's colour.
    func expectInk(_ role: ColourRole, on word: String, in appearance: DesignAppearance, theme: FabricTheme) throws {
        let colour = FabricColor.resolved(role, in: appearance, theme: theme)
        let expected = [colour.red, colour.green, colour.blue].map { Int(($0 * 255).rounded()) }
        let pixels = try pixels(of: word)
        let opaque = pixels.filter { $0.last == 255 }
        let distances = opaque.map { pixel in zip(pixel, expected).map { abs($0 - $1) }.max() ?? 255 }
        let near = distances.count { $0 <= 8 }
        #expect(near >= 2, "\(word) in \(appearance) needs \(role) pixels at \(expected); nearest channel differences \(distances.sorted().prefix(4))")
    }
}

/// The fixture's HTML could not be read as a paragraph.
private enum NoticeFixtureFailure: Error {
    /// A place to append the room mention was missing.
    case missingParagraph
}
