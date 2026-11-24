import AppKit
import CoreText
import FabricComponents
import FabricRichText
import FabricUI
import Testing

@testable import FabricTextLayout

/// The owner's report of 2026-11-24: in the message box an inline code chip stood about twice as far from the word
/// before it as in the sent message, as if two spaces were typed where there was one. The same sentence is typeset by
/// the message box's text system (TextKit 2, in a window of the test's own) and by the transcript's (Core Text through
/// `TextLayoutEngine`), and every glyph that starts a word or a chip must stand at the same distance from the line's
/// first glyph, within half a point, in the same font.
@MainActor
@Suite
struct ComposerCodeAsInTheMessageTests {
    /// One sentence as typed into the box (backticks make the code) and as the HTML it is sent as, with the UTF-16
    /// offsets, in the text without backticks, of the first glyph of each chip and of each word after a chip.
    struct Sentence: CustomTestStringConvertible, Sendable {
        /// What a person types.
        let typed: String
        /// What the box sends, which the transcript lays out.
        let html: String
        /// The offsets whose glyphs are compared.
        let offsets: [Int]

        /// The typed text, as the test's name.
        var testDescription: String { typed }
    }

    /// The owner's sentence with a word after the chip, a chip at the start of a line, two chips in a row, and a chip
    /// that ends the line.
    nonisolated static let sentences = [
        Sentence(typed: "Example of `this` done", html: "Example of <code>this</code> done", offsets: [0, 11, 16]),
        Sentence(typed: "`start` of a line", html: "<code>start</code> of a line", offsets: [0, 6, 9]),
        Sentence(typed: "Two `one` `two` end", html: "Two <code>one</code> <code>two</code> end", offsets: [0, 4, 8, 12]),
        Sentence(typed: "Example of `this`", html: "Example of <code>this</code>", offsets: [0, 8, 11]),
    ]

    /// Each compared glyph stands as far from the start of its line in the box as in the sent message, in the same
    /// font, light and dark: a line's first word does not move when the line holds code, and a chip at the start of a
    /// line pushes its code in by the chip's side, as the sent message does.
    @Test(arguments: [DesignAppearance.light, .dark], sentences)
    func codeStandsWhereTheSentMessagePutsIt(_ appearance: DesignAppearance, sentence: Sentence) throws {
        // Arrange
        let keyboard = ComposerKeyboard()
        defer { keyboard.close() }
        keyboard.view.appearance = NSAppearance(named: appearance == .dark ? .darkAqua : .aqua)
        let message = try Self.prepared(sentence.html, appearance: appearance)

        // Act
        keyboard.type(sentence.typed)
        let padding = try #require(keyboard.view.textLayoutManager?.textContainer).lineFragmentPadding
        let box = try sentence.offsets.map { try Self.boxGlyphX(keyboard.view, at: $0) - padding }
        let boxFonts = try sentence.offsets.map { try Self.boxFont(keyboard.view, at: $0) }
        let sent = try sentence.offsets.map { try Self.messageGlyph(message, at: $0).x }
        let sentFonts = try sentence.offsets.map { try Self.messageGlyph(message, at: $0).font }

        // Assert
        #expect(keyboard.view.string == message.attributedString.string)
        #expect(zip(box, sent).allSatisfy { abs($0 - $1) <= 0.5 }, "box \(box), sent message \(sent)")
        #expect(boxFonts == sentFonts)
    }

    /// The chip in the box covers its code and the chip's padding and edge on each side, as the sent message's chip
    /// does, and the caret at either edge of the chip stands inside it, halfway between the chip's edge and its code, the
    /// same on both sides.
    @Test func chipAndCaretFollowTheCode() throws {
        // Arrange
        let keyboard = ComposerKeyboard()
        defer { keyboard.close() }
        let side = InlineCodeLayout.horizontalPadding + InlineCodeLayout.border

        // Act
        keyboard.type("Example of `this` done")
        let chip = try #require(keyboard.marks.first { $0.kind == .inlineCode })
        let origin = keyboard.view.textContainerOrigin.x
        let first = try Self.boxGlyphX(keyboard.view, at: 11) + origin
        let end = try Self.boxGlyphX(keyboard.view, at: 14) + Self.boxAdvance(keyboard.view, at: 14) + origin
        keyboard.select(NSRange(location: 11, length: 0))
        let leading = try #require(keyboard.view.caretRect()).minX
        keyboard.select(NSRange(location: 15, length: 0))
        let trailing = try #require(keyboard.view.caretRect()).minX

        // Assert
        #expect(abs(chip.rect.minX - (first - side)) <= 0.5, "chip \(chip.rect), code from \(first) to \(end)")
        #expect(abs(chip.rect.maxX - (end + side)) <= 0.5, "chip \(chip.rect), code from \(first) to \(end)")
        #expect(abs(leading - (first - side / 2)) <= 0.5, "caret \(leading), chip \(chip.rect), code from \(first)")
        #expect(abs(trailing - (end + side / 2)) <= 0.5, "caret \(trailing), chip \(chip.rect), code to \(end)")
    }

    /// A code block in the box takes the sent message's code face and size.
    @Test func codeBlockTakesTheSentMessagesFace() throws {
        // Arrange
        let keyboard = ComposerKeyboard()
        defer { keyboard.close() }
        let message = try Self.prepared("<pre><code>let a = 1</code></pre>", appearance: .light)

        // Act
        keyboard.type("```")
        keyboard.press(.returnKey)
        keyboard.type("let a = 1")
        let box = try Self.boxFont(keyboard.view, at: 0)
        let sent = try Self.messageGlyph(message, at: 0).font

        // Assert
        #expect(keyboard.view.string == "let a = 1")
        #expect(box == sent)
    }

    /// Where the glyph at `offset` in the box starts, in text container coordinates. TextKit 2's segment and caret put a
    /// kerned boundary in the middle of its kern, so the line's place is the segment of its first character, which has
    /// no kern before it, and the glyph's place in the line is where Core Text sets it in the line's laid-out text.
    static func boxGlyphX(_ view: ComposerTextView, at offset: Int) throws -> Double {
        let layout = try #require(view.textLayoutManager)
        let content = try #require(view.textContentStorage)
        let location = try #require(content.location(content.documentRange.location, offsetBy: offset))
        layout.ensureLayout(for: layout.documentRange)
        let fragment = try #require(layout.textLayoutFragment(for: location))
        let paragraph = content.offset(from: content.documentRange.location, to: fragment.rangeInElement.location)
        let local = offset - paragraph
        let line = try #require(fragment.textLineFragments.first { NSLocationInRange(local, $0.characterRange) })
        let lineStart = try boxSegment(view, at: paragraph + line.characterRange.location).minX
        let text = line.attributedString.attributedSubstring(from: line.characterRange)
        let runs = CTLineGetGlyphRuns(CTLineCreateWithAttributedString(text)) as? [CTRun] ?? []
        let glyph = try #require(runs.lazy.flatMap(CoreTextBridge.glyphExtents(of:)).first { $0.stringIndex == local - line.characterRange.location })
        return lineStart + glyph.x
    }

    /// The advance of the character at `offset` in the box without the chip's kern.
    static func boxAdvance(_ view: ComposerTextView, at offset: Int) throws -> Double {
        let storage = try #require(view.storage)
        return storage.attributedSubstring(from: NSRange(location: offset, length: 1)).size().width
    }

    /// TextKit 2's standard segment of the character at `offset`.
    private static func boxSegment(_ view: ComposerTextView, at offset: Int) throws -> CGRect {
        let layout = try #require(view.textLayoutManager)
        let content = try #require(view.textContentStorage)
        let start = try #require(content.location(content.documentRange.location, offsetBy: offset))
        let end = try #require(content.location(start, offsetBy: 1))
        let range = try #require(NSTextRange(location: start, end: end))
        layout.ensureLayout(for: range)
        var found: CGRect?
        layout.enumerateTextSegments(in: range, type: .standard, options: []) { _, frame, _, _ in
            found = frame
            return false
        }
        return try #require(found)
    }

    /// The font of the character at `offset` in the box.
    static func boxFont(_ view: ComposerTextView, at offset: Int) throws -> FontSignature {
        let storage = try #require(view.storage)
        let font = try #require(storage.fontAttributes(in: NSRange(location: offset, length: 1))[.font] as? NSFont)
        return FontSignature(font)
    }

    /// The x of the glyph Core Text draws for the source character at `offset` in the laid out message, and its font.
    static func messageGlyph(_ text: PreparedText, at offset: Int) throws -> (x: Double, font: FontSignature) {
        for line in text.lines {
            let runs = CTLineGetGlyphRuns(line.line) as? [CTRun] ?? []
            for run in runs {
                let attributes = CTRunGetAttributes(run) as NSDictionary
                guard attributes[kCTRunDelegateAttributeName] == nil, let font = attributes[kCTFontAttributeName] as? NSFont else { continue }
                if let glyph = CoreTextBridge.glyphExtents(of: run).first(where: { line.sourceOffset(at: $0.stringIndex) == offset }) {
                    return (line.origin.x + glyph.x, FontSignature(font))
                }
            }
        }
        throw MissingGlyph(offset: offset)
    }

    /// Lays out `html` as the transcript lays out a sent message.
    static func prepared(_ html: String, appearance: DesignAppearance) throws -> PreparedText {
        TextLayoutEngine.preparedText(
            for: LayoutRequest(
                document: RichContent.document(html: html), width: try LayoutWidth(points: 600),
                style: .transcript(textSize: .standard, appearance: appearance == .dark ? .dark : .light),
                names: NoMentionNames(), details: .allCollapsed))
    }

    /// No glyph of the message stands for the source character at `offset`.
    struct MissingGlyph: Error {
        /// The character's UTF-16 offset.
        let offset: Int
    }

    /// The font's name and point size, compared without NSFont's equality.
    struct FontSignature: Equatable, CustomStringConvertible {
        /// The resolved font name.
        let name: String
        /// The resolved size in points.
        let size: CGFloat

        /// Reads the two values of `font`.
        init(_ font: NSFont) {
            name = font.fontName
            size = font.pointSize
        }

        /// The name and size, for a failure message.
        var description: String { "\(name) \(size)" }
    }
}
