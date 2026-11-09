import AppKit
import FabricTestHarness
import FabricUI
import Foundation
import Testing

/// `TextFitAudit`'s own checks (set G, W13.2): over labels in an offscreen window whose widths are known, it finds the
/// text a frame cuts and only that, so a locale render that passes it shows every word of the locale whole.
@MainActor
@Suite
struct TextFitAuditTests {
    /// The font of the probes.
    static let font = NSFont.systemFont(ofSize: 13)

    /// The width `text` draws in at the probes' font.
    static func advance(_ text: String) -> CGFloat {
        (text as NSString).size(withAttributes: [.font: font]).width
    }

    /// A centred clipping label whose text is wider than its frame is found too wide; one whose text fits, even into
    /// its padding, is not; a truncating label is found once its text and padding pass its frame.
    @Test func findsTheTextAFrameCuts() {
        // Arrange
        let text = "Erwähnungen"
        let width = Self.advance(text)
        let window = FixtureWindows.make(size: DesignSize(width: 400, height: 200))
        let cut = Self.label(text, x: 10, y: 10, width: width - 3, alignment: .center, mode: .byClipping)
        let whole = Self.label(text, x: 10, y: 60, width: width + 1, alignment: .center, mode: .byClipping)
        let truncated = Self.label(text, x: 10, y: 110, width: width + 1, alignment: .left, mode: .byTruncatingTail)
        [cut, whole, truncated].forEach { window.contentView?.addSubview($0) }

        // Act
        let findings = TextFitAudit.findings(in: window)
        window.close()

        // Assert
        let tooWide = findings.filter { if case .tooWide = $0.kind { true } else { false } }
        #expect(tooWide.count == 2, "\(findings)")
        #expect(tooWide.allSatisfy { $0.text == text })
        #expect(Set(tooWide.map { Int($0.frame.minY) }) == [Int(200 - 10 - 20), Int(200 - 110 - 20)], "\(tooWide.map(\.frame))")
        #expect(!findings.contains { if case .overlaps = $0.kind { true } else { false } }, "\(findings)")
    }

    /// Two labels whose texts cross are found overlapping; side by side they are not.
    @Test func findsTextsThatOverlap() {
        // Arrange
        let window = FixtureWindows.make(size: DesignSize(width: 400, height: 200))
        let first = Self.label("Nachrichten", x: 10, y: 10, width: 120, alignment: .left, mode: .byClipping)
        let second = Self.label("Dateien", x: 60, y: 10, width: 120, alignment: .left, mode: .byClipping)
        let apart = Self.label("Threads", x: 10, y: 100, width: 120, alignment: .left, mode: .byClipping)
        [first, second, apart].forEach { window.contentView?.addSubview($0) }

        // Act
        let findings = TextFitAudit.findings(in: window)
        window.close()

        // Assert
        let overlaps = findings.compactMap { finding -> String? in
            if case .overlaps(let other) = finding.kind { "\(finding.text) | \(other)" } else { nil }
        }
        #expect(overlaps == ["Nachrichten | Dateien"], "\(findings)")
    }

    /// A one-line label at `x`, `y` (from the window's foot), `width` wide and 20 tall.
    static func label(_ text: String, x: CGFloat, y: CGFloat, width: CGFloat, alignment: NSTextAlignment, mode: NSLineBreakMode) -> NSTextField {
        let field = NSTextField(labelWithString: text)
        field.font = font
        field.alignment = alignment
        field.lineBreakMode = mode
        field.frame = NSRect(x: x, y: y, width: width, height: 20)
        return field
    }
}
