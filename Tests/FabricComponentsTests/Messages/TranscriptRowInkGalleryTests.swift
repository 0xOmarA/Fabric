import AppKit
import FabricComponents
import Testing

/// A transcript row's short ink and keyboard cues.
@MainActor
struct TranscriptRowInkGalleryTests {
    /// A prepared sender or time in the assembly's geometry.
    nonisolated struct Line: TranscriptInkLine {
        /// The visible words.
        let text: String
        /// The prepared frame.
        let frame: CGRect
        /// Whether hover or selection reveals the line.
        let showsOnReveal: Bool
        /// The sample font.
        var font: NSFont { .systemFont(ofSize: 13) }
        /// The sample foreground.
        var ink: NSColor { .labelColor }
        /// The line follows its language.
        var alignment: RowLineAlignment { .leading }
        /// The line uses its natural baseline.
        var baseline: CGFloat? { nil }
        /// Mirrors a prepared line with its content.
        func placed(at frame: CGRect) -> Line {
            Line(text: text, frame: frame, showsOnReveal: showsOnReveal)
        }
    }

    /// A quiet glyph on the sample row.
    nonisolated struct Mark: TranscriptInkMark {
        /// The glyph's prepared frame.
        let frame: CGRect
        /// The glyph stays visible.
        var showsOnReveal: Bool { false }
        /// The colour and symbol passed by the host.
        @MainActor var paint: TranscriptMarkPaint {
            .symbol(NSImage(systemSymbolName: "lock.slash", accessibilityDescription: nil), ink: .systemRed)
        }
        /// Mirrors the glyph's prepared frame.
        func placed(at frame: CGRect) -> Mark { Mark(frame: frame) }
    }

    /// Keyboard selection leaves the words readable and exposes the gutter time.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func keyboardSelectionHighlightsTheRowWithoutAlteredText(_ appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let size = CGSize(width: 320, height: 48)
        let row = TranscriptRowChrome(frame: CGRect(origin: .zero, size: size))
        let view = TranscriptInkView<Line, Mark>(frame: row.bounds)
        row.wantsLayer = true
        row.addSubview(view)
        row.installChrome(below: view)
        let time = Line(text: "9:14", frame: CGRect(x: 12, y: 14, width: 48, height: 20), showsOnReveal: true)
        let text = Line(text: "Good morning", frame: CGRect(x: 64, y: 14, width: 136, height: 20), showsOnReveal: false)
        let glyph = Mark(frame: CGRect(x: 206, y: 14, width: 20, height: 20))

        // Act
        view.show([time, text], marks: [glyph])
        let before = view.shownLines
        view.reveal = .revealed
        row.showSelectionChrome(focused: true, highlighted: true, fill: .quaternaryLabelColor, accent: .systemBlue, focus: .systemBlue)
        let picture = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in row })
        let after = view.shownLines
        view.userInterfaceLayoutDirection = .rightToLeft

        // Assert
        #expect(before == [text] && after == [time, text])
        #expect(view.shownLines[0].frame.minX == 260)
        #expect(view.shownMarks[0].frame.minX == 94)
        #expect(row.showsSelectionChrome)
        try TranscriptOverlayGalleryTests.write(picture, name: "transcript-row", appearance: appearance)
    }
}
