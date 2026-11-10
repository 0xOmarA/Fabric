import AppKit
import FabricTestHarness
import FabricUI
import Foundation
import Testing

/// `TextFitAudit`'s own checks (set G, W13.2): over labels in an offscreen window whose widths and places are known, it
/// finds the text a frame cuts, drawn where it cannot show or squeezed to nothing, and only that, so a locale render that
/// passes it shows every word of the locale whole.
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
    /// its padding, is not; a truncating label is found once its text and padding pass its frame, but not one whose
    /// value carries its own truncating paragraph style, which draws into its padding as a clipping label does.
    @Test func findsTheTextAFrameCuts() {
        // Arrange
        let text = "Erwähnungen"
        let width = Self.advance(text)
        let window = FixtureWindows.make(size: DesignSize(width: 400, height: 200))
        let cut = Self.label(text, x: 10, y: 10, width: width - 3, alignment: .center, mode: .byClipping)
        let whole = Self.label(text, x: 10, y: 60, width: width + 1, alignment: .center, mode: .byClipping)
        let truncated = Self.label(text, x: 10, y: 110, width: width + 1, alignment: .left, mode: .byTruncatingTail)
        let styled = Self.label(text, x: 10, y: 160, width: width + 3, alignment: .left, mode: .byTruncatingTail)
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        styled.attributedStringValue = NSAttributedString(string: text, attributes: [.font: Self.font, .paragraphStyle: style])
        [cut, whole, truncated, styled].forEach { window.contentView?.addSubview($0) }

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

    /// A shown label placed off the window, one its clipping holder cuts and a tab whose cell draws its title outside the
    /// tab (as the header's tab cell did in Arabic, W13.2) are each found drawn outside where their view shows; a label
    /// that overflows a holder that does not clip draws whole, and a label half scrolled out of a scroll view's clip
    /// view is scrolling: neither is found.
    @Test func findsTextDrawnOutsideWhereItsViewShows() {
        // Arrange
        let window = FixtureWindows.make(size: DesignSize(width: 400, height: 300))
        let offWindow = Self.label("Nachrichten", x: -500, y: 10, width: 120, alignment: .left, mode: .byClipping)
        let clipping = NSView(frame: NSRect(x: 10, y: 60, width: 60, height: 30))
        clipping.clipsToBounds = true
        clipping.addSubview(Self.label("Angeheftet", x: 30, y: 5, width: 120, alignment: .left, mode: .byClipping))
        let open = NSView(frame: NSRect(x: 10, y: 160, width: 60, height: 30))
        open.clipsToBounds = false
        open.addSubview(Self.label("Unterhaltungen", x: 30, y: 5, width: 120, alignment: .left, mode: .byClipping))
        let tab = NSButton(frame: NSRect(x: 10, y: 110, width: 80, height: 20))
        tab.cell = FarTitleCell(textCell: "Dateien")
        tab.isBordered = false
        let scroll = NSScrollView(frame: NSRect(x: 200, y: 10, width: 150, height: 100))
        let document = NSView(frame: NSRect(x: 0, y: 0, width: 150, height: 400))
        document.addSubview(Self.label("Threads", x: 10, y: 90, width: 120, alignment: .left, mode: .byClipping))
        document.addSubview(Self.label("Gestern", x: 10, y: 300, width: 120, alignment: .left, mode: .byClipping))
        scroll.documentView = document
        [offWindow, clipping, open, tab, scroll].forEach { window.contentView?.addSubview($0) }

        // Act
        let findings = TextFitAudit.findings(in: window)
        window.close()

        // Assert
        let outside = findings.filter { if case .drawnOutside = $0.kind { true } else { false } }
        #expect(Set(outside.map(\.text)) == ["Nachrichten", "Angeheftet", "Dateien"], "\(findings)")
        #expect(outside.allSatisfy { $0.hidesText })
        #expect(findings.count == outside.count, "\(findings)")
    }

    /// A shown label squeezed to no width shows none of its text and is found; the same label at its width is not.
    @Test func findsALabelSqueezedToNothing() {
        // Arrange
        let text = "Erwähnungen"
        let window = FixtureWindows.make(size: DesignSize(width: 400, height: 200))
        let squeezed = Self.label(text, x: 10, y: 10, width: 0, alignment: .center, mode: .byClipping)
        let whole = Self.label(text, x: 10, y: 60, width: Self.advance(text) + 1, alignment: .center, mode: .byClipping)
        [squeezed, whole].forEach { window.contentView?.addSubview($0) }

        // Act
        let findings = TextFitAudit.findings(in: window)
        window.close()

        // Assert
        #expect(findings.map(\.kind) == [.collapsed], "\(findings)")
        #expect(findings.allSatisfy { $0.text == text && $0.hidesText && Int($0.frame.minY) == 200 - 10 - 20 }, "\(findings)")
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

/// A button cell that lays its title out 10,000 pt before the button's leading edge, as the header's tab cell measured
/// a right-aligned title's ink in a 10,000 pt box.
private final class FarTitleCell: NSButtonCell {
    /// The title, its size, 10,000 pt before `rect`.
    override func titleRect(forBounds rect: NSRect) -> NSRect {
        let size = attributedTitle.size()
        return NSRect(x: rect.minX - 10_000, y: rect.minY, width: size.width, height: size.height)
    }
}
