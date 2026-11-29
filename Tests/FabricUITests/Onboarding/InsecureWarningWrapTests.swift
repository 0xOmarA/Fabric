import AppKit
@testable import FabricUI
import Testing

/// The sign-in page's local-network warning (DESIGN 3.22): its outline triangle, then the sentence.
@MainActor
@Suite
struct InsecureWarningWrapTests {
    /// Mistake: the warning wrapped with its second line under the triangle, not under its words (V2N-27). Laid out
    /// narrower than the sentence, every line after the first starts where the sentence does, the triangle and its space
    /// in, and the first line at the column's leading edge; a line's start is its first glyph's left edge.
    @Test func aWrappedWarningLineStartsUnderItsSentence() throws {
        // Arrange
        let text = SetupText.body(.insecureWarning(AuthCopy.insecureWarning))
        let storage = NSTextStorage(attributedString: text)
        let layout = NSLayoutManager()
        let container = NSTextContainer(size: CGSize(width: 300, height: CGFloat.greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        layout.addTextContainer(container)
        storage.addLayoutManager(layout)
        let sentenceStart = (text.string as NSString).range(of: "This").location

        // Act
        layout.ensureLayout(for: container)
        let glyphs = (0..<layout.numberOfGlyphs).map { layout.boundingRect(forGlyphRange: NSRange(location: $0, length: 1), in: container) }
        let tops = glyphs.map(\.minY).reduce(into: [CGFloat]()) { tops, top in if tops.last.map({ top > $0 + 1 }) ?? true { tops.append(top) } }
        let lines = tops.compactMap { top in glyphs.first { abs($0.minY - top) <= 1 } }
        let sentenceX = glyphs[layout.glyphIndexForCharacter(at: sentenceStart)].minX

        // Assert
        #expect(lines.count >= 2, "the warning did not wrap at 300 pt: \(lines)")
        #expect(abs((lines.first?.minX ?? -1) - 0) < 0.5, "\(lines)")
        #expect(sentenceX > 10, "the sentence starts at \(sentenceX)")
        for line in lines.dropFirst() {
            #expect(abs(line.minX - sentenceX) < 1, "a wrapped line starts at \(line.minX), the sentence at \(sentenceX)")
        }
    }
}
