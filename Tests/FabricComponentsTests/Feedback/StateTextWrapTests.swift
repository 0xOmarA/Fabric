import AppKit
import FabricComponents
import Testing

/// A state's sentence never ends on one word alone (V2N-4: "Messages that mention you appear here." broke with "here."
/// alone on its second line in a 300 pt pane).
@MainActor
struct StateTextWrapTests {
    /// The words on the last line of `text` laid out `width` wide.
    static func lastLine(of text: NSAttributedString, width: CGFloat) -> String {
        let storage = NSTextContentStorage()
        storage.attributedString = text
        let layout = NSTextLayoutManager()
        storage.addTextLayoutManager(layout)
        let container = NSTextContainer(size: CGSize(width: width, height: 10_000))
        container.lineFragmentPadding = 0
        layout.textContainer = container
        layout.ensureLayout(for: layout.documentRange)
        var lines: [String] = []
        layout.enumerateTextLayoutFragments(from: layout.documentRange.location, options: [.ensuresLayout]) { fragment in
            lines += fragment.textLineFragments.map { $0.attributedString.attributedSubstring(from: $0.characterRange).string }
            return true
        }
        return lines.last?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    /// Mistake: a state's sentence wrapping as plain text does, leaving the last word alone at some width.
    @Test func theSentenceNeverEndsOnOneWordAlone() throws {
        // Arrange
        let sentence = "Messages that mention you appear here."
        let attributes: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 13)]
        let plain = NSAttributedString(string: sentence, attributes: attributes)
        let orphaned = try #require((120...320).map(CGFloat.init).first { Self.lastLine(of: plain, width: $0) == "here." })

        // Act
        let styled = ContentStateView.styledText(ContentStateView.keepingLastWordsTogether(sentence), attributes: attributes, alignment: .center)
        let last = Self.lastLine(of: styled, width: orphaned)

        // Assert
        #expect(last.split(whereSeparator: { $0 == " " || $0 == "\u{00A0}" }).count >= 2, "at \(orphaned) pt the last line is “\(last)”")
    }
}
