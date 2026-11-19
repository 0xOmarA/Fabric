import AppKit
import CoreText
import FabricRichText
import FabricUI
import Testing

@testable import FabricTextLayout

/// Message chips use the design roles and keep source selection and hit testing aligned.
@MainActor
struct InlineCodeMessageTextTests {
    /// A transcript line with code and surrounding body text.
    static let html = "before <code>code</code> after"
    /// The same roles with a chip long enough to continue on the next visual line.
    static let wrappedHTML = "before <code>code code code code</code> after"

    /// Both code fragments carry the code role's exact font and ink, and the words before and after carry the body role's.
    @Test(arguments: [DesignAppearance.light, .dark], [false, true])
    func inlineCodeUsesItsDesignRoles(_ appearance: DesignAppearance, wraps: Bool) throws {
        // Arrange
        let text = try Self.prepared(wraps ? Self.wrappedHTML : Self.html, appearance: appearance, width: wraps ? 160 : 600)
        let expectedCode = FontSignature(FabricFont.font(.inlineCode))
        let expectedBody = FontSignature(FabricFont.font(.messageBody))
        let expectedInk = Self.channels(of: FabricColor.resolved(.inlineCodeText, in: appearance).color.cgColor)
        let code = "before ".utf16.count..<(text.attributedString.length - " after".utf16.count)
        let expectedFonts = text.lines.map { line in
            Dictionary(uniqueKeysWithValues: line.range.utf16Range.map { ($0, code.contains($0) ? expectedCode : expectedBody) })
        }

        // Act
        let fonts = text.lines.map(Self.visibleFonts(in:))
        let inks = text.lines.map { $0.inkSegments.map { $0.colour.map(Self.channels(of:)) } }
        let words = text.lines.map { text.text(in: $0.range) }

        // Assert
        #expect(words.first?.hasPrefix("before code") == true)
        #expect(words.last?.hasSuffix("code after") == true)
        #expect(fonts == expectedFonts)
        if wraps {
            #expect(inks == [[nil, expectedInk], [expectedInk, nil]])
        } else {
            #expect(inks == [[nil, expectedInk, nil]])
        }
        #expect(TextDecorationStyle.isBehindText(.inlineCode))
    }

    /// A pointer drag over the word following a chip selects that word, even when the code wraps first.
    @Test(arguments: [
        "before <code>code</code> after",
        "before <code>alpha beta gamma delta epsilon zeta eta theta iota kappa lambda mu</code> after",
    ])
    func draggingAfterCodeSelectsTheSourceWord(_ html: String) throws {
        // Arrange
        let text = try Self.prepared(html, appearance: .light, width: 160)
        let suffix = (text.attributedString.string as NSString).range(of: "after")
        let word = text.snapped(suffix.location..<NSMaxRange(suffix))
        let rect = try #require(text.selectionRects(for: word).first)
        let view = MessageTextView(frame: CGRect(origin: .zero, size: CGSize(width: text.size.width, height: text.size.height)))
        view.show(text)

        // Act
        let y = rect.y + rect.height / 2
        let hit = text.characterIndex(at: LayoutPoint(x: rect.x + rect.width / 2, y: y))
        let drag = text.range(from: LayoutPoint(x: rect.x + 0.1, y: y), to: LayoutPoint(x: rect.maxX - 0.1, y: y))
        view.select(drag)

        // Assert
        #expect(word.utf16Range.contains(hit.utf16Offset))
        #expect(drag == word)
        #expect(view.lookUpTextOfSelection?.string == "after")
    }

    /// Lays out a message with the same sheet as the transcript.
    private static func prepared(_ html: String, appearance: DesignAppearance, width: Double = 600) throws -> PreparedText {
        TextLayoutEngine.preparedText(
            for: LayoutRequest(
                document: RichContent.document(html: html), width: try LayoutWidth(points: width),
                style: .transcript(textSize: .standard, appearance: appearance == .dark ? .dark : .light),
                names: NoMentionNames(), details: .allCollapsed))
    }

    /// The actual glyph runs' fonts by source offset. The delegate runs are blank chip edges.
    private static func visibleFonts(in line: PreparedLine) -> [Int: FontSignature] {
        /// The glyph runs read from Core Text.
        let runs = CTLineGetGlyphRuns(line.line) as? [CTRun] ?? []
        return runs.reduce(into: [:]) { fonts, run in
            /// The keys of the actual glyph run.
            let attributes = CTRunGetAttributes(run) as NSDictionary
            guard attributes[kCTRunDelegateAttributeName] == nil, let font = attributes[kCTFontAttributeName] as? NSFont else { return }
            /// The run's range in the string Core Text shaped.
            let range = CTRunGetStringRange(run)
            /// The run's range in the original message.
            let source = line.sourceOffset(at: range.location)..<line.sourceOffset(at: range.location + range.length)
            /// The concrete font used for this run.
            let signature = FontSignature(font)
            for offset in source {
                fonts[offset] = signature
            }
        }
    }

    /// The colour's sRGB channels at the precision the design roles define.
    private static func channels(of color: CGColor) -> [Int] {
        color.converted(to: SRGBValue.colourSpace, intent: .defaultIntent, options: nil)?.components?.map { Int(($0 * 255).rounded()) } ?? []
    }

    /// The concrete font name and point size Core Text draws.
    private struct FontSignature: Equatable {
        /// The resolved font name.
        let name: String
        /// The resolved size in points.
        let size: CGFloat

        /// Captures the two values without relying on NSFont equality.
        init(_ font: NSFont) {
            name = font.fontName
            size = font.pointSize
        }
    }
}
