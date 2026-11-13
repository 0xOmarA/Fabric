import AppKit
import FabricTestHarness
import Testing

/// The sidecar's text runs of a plain `NSTextView` (DESIGN.md 5.4 step 6), which `ViewSnapshotter` reads from the
/// text view's storage through `attributedString()`.
@MainActor
@Suite
struct TextViewRunsTests {
    /// A text view whose text has two fonts is recorded as two runs, each with its own text and font.
    @Test func textViewRecordsEachFontRunOfItsText() throws {
        // Arrange
        let window = FixtureWindows.make(size: DesignSize(width: 400, height: 200))
        let text = NSTextView(frame: NSRect(x: 20, y: 20, width: 300, height: 100))
        text.string = "Bold plain"
        text.setFont(.boldSystemFont(ofSize: 13), range: NSRange(location: 0, length: 4))
        text.setFont(.systemFont(ofSize: 13), range: NSRange(location: 4, length: 6))
        window.contentView?.addSubview(text)

        // Act
        let snapshot = ViewSnapshotter.snapshot(of: window)
        window.close()

        // Assert
        let record = try #require(snapshot.views.first { $0.className == "NSTextView" })
        #expect(record.textRuns.map(\.text) == ["Bold", " plain"], "\(record.textRuns)")
        #expect(record.textRuns.map(\.font) == [NSFont.boldSystemFont(ofSize: 13).fontName, NSFont.systemFont(ofSize: 13).fontName])
    }
}
