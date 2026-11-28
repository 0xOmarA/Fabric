import AppKit
import FabricUI
import Testing

/// A link's trailing symbol (the sign-in page's "Other Sign-In Options" chevron) is drawn right after its words.
@MainActor
struct LinkTrailingSymbolTests {
    /// Mistake: every refresh of the link (its contrast, the pointer over it) added another thin space and chevron to the
    /// title, so the sign-in page drew its words off centre with the chevron 48 pt past them or not at all (V2N-27):
    /// after the refreshes the window makes, the title holds one chevron, the drawn link shows ink in the 12 pt after its
    /// words, and the link is no wider than its words, the gap and the chevron.
    @Test func theChevronFollowsTheWords() throws {
        // Arrange
        let font = NSFont.systemFont(ofSize: 15)
        let symbol = SymbolUse(.chevronDown, 9, .semibold)
        let button = ContentLinkButton(title: "Other Sign-In Options", font: font, trailingSymbol: symbol)
        let words = NSAttributedString(string: "Other Sign-In Options", attributes: [.font: font]).size().width
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 400, height: 60), styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .aqua)
        window.contentView = NSView(frame: CGRect(x: 0, y: 0, width: 400, height: 60))
        window.contentView?.addSubview(button)
        button.setFrameOrigin(CGPoint(x: 20, y: 20))
        defer { window.close() }

        // Act
        button.contrast = .increased
        button.contrast = .standard
        button.pointerHoverChanged(true)
        button.pointerHoverChanged(false)
        let chevrons = button.attributedTitle.string.filter { $0 == "\u{FFFC}" }.count
        let size = button.intrinsicContentSize
        button.setFrameSize(size)
        let rep = try #require(button.bitmapImageRepForCachingDisplay(in: button.bounds))
        button.cacheDisplay(in: button.bounds, to: rep)
        let scale = CGFloat(rep.pixelsWide) / button.bounds.width
        let start = Int((words + 2) * scale)
        let end = min(Int((words + 12) * scale), rep.pixelsWide)
        let inked = (start..<max(start, end)).contains { x in
            (0..<rep.pixelsHigh).contains { y in (rep.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.3 }
        }

        // Assert
        #expect(chevrons == 1, "\(button.attributedTitle.string.debugDescription)")
        #expect(inked, "no ink between \(words + 2) and \(words + 12) pt of a \(size.width) pt link")
        #expect(size.width <= words + 6 + 12, "\(size.width) pt for \(words) pt of words")
    }
}
