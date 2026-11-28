import AppKit
import FabricComponents
import Testing

/// N28M-12: View Source shows the stored JSON wrapping between its tokens, never inside a key or an ID, copies the stored
/// text exactly, and starts its text 12 pt from the window's edge, as the failed-read line does.
@MainActor
@Suite
struct ReferenceSourceTextTests {
    /// A stored event on one line, 560 pt wide: every line ends after a `,`, `:`, `{` or `[`, so `origin_server_ts`,
    /// `unsigned` and the room ID each stay on one line; a copy of the whole text is the stored text.
    @Test func theSourceWrapsBetweenTokensAndCopiesTheStoredText() throws {
        // Arrange
        let source = #"{"content":{"body":"hello","msgtype":"m.text"},"event_id":"$abcdefghijklmnopqrstuvwxyz0123456789ABCDEFG","origin_server_ts":1764320000000,"room_id":"!room0:fabric.test","sender":"@alice:fabric.test","type":"m.room.message","unsigned":{"age":1234,"transaction_id":"fabric-0123456789abcdef"}}"#
        let view = ReferenceTextView(text: source, title: "Source", font: .monospacedSystemFont(ofSize: 12, weight: .regular), size: CGSize(width: 560, height: 480))
        let layout = try #require(view.bodyLayout)
        let container = try #require(layout.textContainers.first)

        // Act
        layout.ensureLayout(for: container)
        let shown = view.shownText as NSString
        var endings: [String] = []
        func character(before glyph: Int) -> String {
            var index = layout.characterIndexForGlyph(at: glyph - 1)
            while index > 0, shown.substring(with: NSRange(location: index, length: 1)) == "\u{200B}" {
                index -= 1
            }
            return shown.substring(with: NSRange(location: index, length: 1))
        }
        var lineTop: CGFloat?
        for glyph in 0..<layout.numberOfGlyphs {
            let top = layout.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: container).minY
            if let lineTop, top > lineTop {
                endings.append(character(before: glyph))
            }
            lineTop = top
        }
        endings.append(character(before: layout.numberOfGlyphs))
        let copied = view.copied(NSRange(location: 0, length: shown.length))

        // Assert
        #expect(endings.count > 1, "a 560 pt window wraps the event")
        #expect(endings.dropLast().allSatisfy { [",", ":", "{", "["].contains($0) }, "every line but the last ends between tokens: \(endings)")
        #expect(copied == source)
    }

    /// The text starts 12 pt from the window's edges.
    @Test func theTextStartsTwelvePointsIn() {
        // Arrange
        let view = ReferenceTextView(text: "{}", title: "Source", font: .systemFont(ofSize: 12), size: CGSize(width: 300, height: 200))

        // Act
        let start = view.textStart

        // Assert
        #expect(start == CGPoint(x: 12, y: 12) && ReferenceTextView.textInset == 12)
    }
}
