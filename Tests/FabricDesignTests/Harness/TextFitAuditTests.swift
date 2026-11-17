import AppKit
import FabricTestHarness
import FabricUI
import Foundation
import SwiftUI
import Testing

/// `TextFitAudit`'s own checks (set G, W13.2): over labels, search fields and hosted SwiftUI texts in an offscreen
/// window whose widths and places are known, it finds the text a frame cuts, drawn where it cannot show or squeezed to
/// nothing, and texts drawn over each other, a label inside a field over the field's value included, and only that, so
/// a locale render that passes it shows every word of the locale whole and apart.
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

    /// A label inside a search field over the field's right-aligned value is found overlapping it; the same label beside
    /// a left-aligned value is not. W13.2's Arabic S4 drew the query "glass" over the band field's scope label
    /// "example.org" while the audit saw neither: it never looked inside a field and held a view and its subviews apart.
    @Test func findsALabelInsideAFieldOverTheFieldsValue() {
        // Arrange
        let window = FixtureWindows.make(size: DesignSize(width: 400, height: 200))
        let over = Self.searchField("glass", alignment: .right, y: 20)
        let beside = Self.searchField("glass", alignment: .left, y: 120)
        [over, beside].forEach { field in
            field.addSubview(Self.scopeLabel(in: field))
            window.contentView?.addSubview(field)
        }

        // Act
        let findings = TextFitAudit.findings(in: window)
        window.close()

        // Assert
        #expect(Self.overlaps(in: findings) == ["example.org | glass"], "\(findings)")
        #expect(findings.filter(\.blocksWhateverTheWords).count == 1, "\(findings)")
        let frame = findings.first { if case .overlaps = $0.kind { true } else { false } }?.frame
        #expect(frame.map { Int($0.minY) > 200 - 120 } == true, "the overlap is in the right-aligned field, at the window's foot: \(String(describing: frame))")
    }

    /// While a field is edited, its field editor draws the value: a right-aligned query under a label inside the field
    /// is found overlapping it, once (the field draws no value of its own while edited); a left-aligned query beside
    /// the label is not.
    @Test func findsAFocusedFieldsQueryUnderALabelInsideIt() throws {
        for (alignment, expected) in [(NSTextAlignment.right, ["example.org | glass"]), (.left, [])] {
            // Arrange
            let window = FixtureWindows.make(size: DesignSize(width: 400, height: 200))
            let field = Self.searchField("glass", alignment: alignment, y: 20)
            field.addSubview(Self.scopeLabel(in: field))
            window.contentView?.addSubview(field)
            try #require(window.makeFirstResponder(field))
            let editor = try #require(field.currentEditor() as? NSTextView)
            try #require(editor.isFieldEditor && editor.isDescendant(of: field))

            // Act
            let findings = TextFitAudit.findings(in: window)
            window.close()

            // Assert
            #expect(Self.overlaps(in: findings) == expected, "\(alignment.rawValue): \(findings)")
            #expect(findings.count == expected.count, "\(alignment.rawValue): \(findings)")
        }
    }

    /// Hosted SwiftUI texts drawn over each other, and one under an AppKit label, are found overlapping; a SwiftUI text
    /// alone is not. The audit reads their frames from their accessibility elements (`DrawnTextReader`).
    @Test func findsHostedTextsOverEachOtherOrUnderAnAppKitLabel() throws {
        // Arrange
        DrawnTextReader.enable()
        let window = FixtureWindows.make(size: DesignSize(width: 400, height: 200))
        let host = NSHostingView(rootView: OverlappingHostedTexts())
        host.frame = NSRect(x: 0, y: 0, width: 400, height: 200)
        window.contentView?.addSubview(host)
        window.contentView?.addSubview(Self.label("Speicherort", x: 20, y: 200 - 110 - 18, width: 120, alignment: .left, mode: .byClipping))
        WindowRenderer.settle(window, try #require(FrameView.of(window)))

        // Act
        let findings = TextFitAudit.findings(in: window)
        let hosted = DrawnTextReader.texts(of: window).map(\.text)
        window.close()

        // Assert
        #expect(Set(hosted) == ["Herunterladen", "Hilfe", "Speicher", "Cache"], "\(hosted)")
        #expect(Set(Self.overlaps(in: findings)) == ["Herunterladen | Hilfe", "Cache | Speicherort"], "\(findings)")
        #expect(findings.count == 2, "\(findings)")
    }

    /// Hosted texts in a scroll view (a Settings pane longer than its window): one below the fold, which scrolling shows,
    /// is no finding; one cut off at the scroll view's side, which scrolling up and down never shows, is; one under
    /// another inside the scrolled content still overlaps; and one cut off by an ancestor that does not scroll, past the
    /// window's edge, is found as before.
    @Test func hostedTextBelowAScrollViewsFoldIsShownAndEveryOtherCutStillIsNot() throws {
        // Arrange
        DrawnTextReader.enable()
        let window = FixtureWindows.make(size: DesignSize(width: 400, height: 300))
        let scroll = NSScrollView(frame: NSRect(x: 20, y: 180, width: 200, height: 100))
        let document = NSHostingView(rootView: ScrolledHostedTexts())
        document.frame = NSRect(x: 0, y: 0, width: 200, height: 400)
        scroll.documentView = document
        let clip = NSView(frame: NSRect(x: 250, y: 0, width: 140, height: 60))
        clip.clipsToBounds = true
        let unscrolled = NSHostingView(rootView: UnscrolledHostedText())
        unscrolled.frame = NSRect(x: 0, y: -100, width: 140, height: 160)
        clip.addSubview(unscrolled)
        window.contentView?.addSubview(scroll)
        window.contentView?.addSubview(clip)
        WindowRenderer.settle(window, try #require(FrameView.of(window)))

        // Act
        let findings = TextFitAudit.findings(in: window)
        let hosted = DrawnTextReader.texts(of: window).map(\.text)
        window.close()

        // Assert
        let outside = findings.filter { if case .drawnOutside = $0.kind { true } else { false } }
        #expect(Set(hosted).isSuperset(of: ["Oben", "Unten", "Seitlich abgeschnitten", "Abgeschnitten"]), "\(hosted)")
        #expect(Set(outside.map(\.text)) == ["Seitlich abgeschnitten", "Abgeschnitten"], "\(findings)")
        #expect(Self.overlaps(in: findings) == ["Darunter | Über"], "\(findings)")
        #expect(findings.count == 3, "\(findings)")
    }

    /// Each overlap in `findings` as its two texts in order, joined by " | ".
    static func overlaps(in findings: [TextFitFinding]) -> [String] {
        findings.compactMap { finding -> String? in
            if case .overlaps(let other) = finding.kind { [finding.text, other].sorted().joined(separator: " | ") } else { nil }
        }
    }

    /// A search field 300 pt wide and 28 tall at `y` (from the window's foot), 10 pt in, holding `value` with
    /// `alignment`.
    static func searchField(_ value: String, alignment: NSTextAlignment, y: CGFloat) -> NSSearchField {
        let field = NSSearchField(frame: NSRect(x: 10, y: y, width: 300, height: 28))
        field.font = font
        field.alignment = alignment
        field.stringValue = value
        return field
    }

    /// The band field's scope label in `field`: "example.org" ending 26 pt before the field's right end, as
    /// `SearchFieldController` placed it before right to left moved it.
    static func scopeLabel(in field: NSSearchField) -> NSTextField {
        let width = advance("example.org") + 4
        return label("example.org", x: field.bounds.width - 26 - width, y: (field.bounds.height - 20) / 2, width: width, alignment: .right, mode: .byClipping)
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

/// Four hosted texts at known places from the top left: "Hilfe" over "Herunterladen", "Speicher" alone, and "Cache"
/// where the test puts an AppKit label over it.
private struct OverlappingHostedTexts: View {
    /// The texts.
    var body: some View {
        ZStack(alignment: .topLeading) {
            Text("Herunterladen").padding(.leading, 10).padding(.top, 10)
            Text("Hilfe").padding(.leading, 40).padding(.top, 12)
            Text("Speicher").padding(.leading, 200).padding(.top, 60)
            Text("Cache").padding(.leading, 10).padding(.top, 110)
        }
        .font(.system(size: 13))
        .frame(width: 400, height: 200, alignment: .topLeading)
    }
}

/// The content of a scroll view 200 by 100 pt over a document 400 pt tall, from the top left: "Oben" in view, "Unten"
/// below the fold, "Seitlich abgeschnitten" starting near the document's right edge and running past it, and "Über"
/// drawn over "Darunter".
private struct ScrolledHostedTexts: View {
    /// The texts.
    var body: some View {
        ZStack(alignment: .topLeading) {
            Text("Oben").padding(.leading, 10).padding(.top, 10)
            Text("Unten").padding(.leading, 10).padding(.top, 300)
            Text("Seitlich abgeschnitten").fixedSize().padding(.leading, 170).padding(.top, 40)
            Text("Darunter").padding(.leading, 10).padding(.top, 60)
            Text("Über").padding(.leading, 14).padding(.top, 62)
        }
        .font(.system(size: 13))
        .frame(width: 200, height: 400, alignment: .topLeading)
    }
}

/// A text 120 pt down a hosting view 160 pt tall, which the test places so that its lower part, the text included,
/// lies past the window's bottom edge inside a clipping view that does not scroll.
private struct UnscrolledHostedText: View {
    /// The text.
    var body: some View {
        ZStack(alignment: .topLeading) {
            Text("Abgeschnitten").padding(.leading, 10).padding(.top, 120)
        }
        .font(.system(size: 13))
        .frame(width: 140, height: 160, alignment: .topLeading)
    }
}
