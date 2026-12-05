import AppKit
import FabricComponents
import Testing

/// Slack's sidebar find field (C32): the box inside the view's reach for the halo, the glyph, the text and the clear
/// button where the reference Slack puts them in Home and in the DMs view; only the box takes clicks and is reported to
/// assistive applications; Escape clears the text and keeps the field, Down hands the keyboard on.
@MainActor
struct SidebarFindFieldTests {
    /// A field with plain colours and blank 16 pt glyphs.
    static func field() -> SidebarFindField {
        let glyph = NSImage(size: NSSize(width: 16, height: 16))
        return SidebarFindField(font: .systemFont(ofSize: 13), findGlyph: glyph, clearGlyph: glyph, clearLabel: "Clear text") { _ in
            SidebarFindField.Palette(text: .white, placeholder: .gray, fill: .black, edge: .gray, ring: .blue, halo: .blue)
        }
    }

    /// The box is 28 pt tall under the band's top and 8 pt in from the pane's sides; the view reaches 5 pt past it on
    /// every side; Home's band keeps the 4 pt gap and the list's 6 pt lead under the box, the DMs view's the gap only.
    @Test func boxSitsUnderTheHeaderWithTheHaloReachAround() {
        // Arrange
        let pane: (top: CGFloat, minX: CGFloat, maxX: CGFloat) = (500, 1, 318)

        // Act
        let frame = SidebarFindFieldMetrics.frame(top: pane.top, minX: pane.minX, maxX: pane.maxX)

        // Assert
        #expect(SidebarFindFieldMetrics.box(in: frame) == NSRect(x: 9, y: 472, width: 301, height: 28))
        #expect(frame == NSRect(x: 4, y: 467, width: 311, height: 38))
        #expect(SidebarFindFieldMetrics.band(.conversations) == 38 && SidebarFindFieldMetrics.band(.directMessages) == 32)
    }

    /// The glyph's 16 pt square stands 5 pt into Home's box and 9 pt into the DMs view's, centred on the box; the text
    /// cell starts 23 and 31 pt in (AppKit draws its text 2 pt further, where Slack's stands) and stops 4 pt before the
    /// clear button, an 18 pt square 5 pt from the box's trailing edge, centred on it.
    @Test(arguments: [SidebarFindField.Variant.conversations, .directMessages])
    func glyphTextAndClearButtonSitWhereSlacksDo(variant: SidebarFindField.Variant) throws {
        // Arrange
        let field = Self.field()
        field.frame = SidebarFindFieldMetrics.frame(top: 38, minX: 0, maxX: 317)
        field.variant = variant
        let cell = try #require(field.cell as? SidebarFindCell)
        let box = SidebarFindFieldMetrics.box(in: field.bounds)

        // Act
        let glyph = field.glyphRect(of: NSSize(width: 16, height: 16))
        let text = cell.searchTextRect(forBounds: field.bounds)
        let clear = cell.cancelButtonRect(forBounds: field.bounds)

        // Assert
        #expect(glyph == NSRect(x: box.minX + variant.glyphInset, y: box.minY + 6, width: 16, height: 16))
        #expect(variant.glyphInset == (variant == .conversations ? 5 : 9))
        #expect(text.minX == box.minX + (variant == .conversations ? 23 : 31) && text.maxX == clear.minX - 4)
        #expect(clear == NSRect(x: box.maxX - 23, y: box.minY + 5, width: 18, height: 18))
    }

    /// A click in the halo's reach passes to what lies below; one in the box reaches the field. Assistive applications
    /// are told the box once the host can place it on the screen.
    @Test func onlyTheBoxTakesClicksAndIsReported() {
        // Arrange
        let host = NSView(frame: NSRect(x: 0, y: 0, width: 317, height: 100))
        let field = Self.field()
        field.frame = SidebarFindFieldMetrics.frame(top: 90, minX: 0, maxX: 317)
        host.addSubview(field)
        field.screenFrame = { view, rect in view.convert(rect, to: nil) }

        // Act
        let inReach = field.hitTest(NSPoint(x: 5, y: field.frame.midY))
        let inBox = field.hitTest(NSPoint(x: 20, y: field.frame.midY))
        let reported = field.accessibilityFrame()

        // Assert
        #expect(inReach == nil && inBox != nil)
        #expect(reported == NSRect(x: 8, y: 62, width: 301, height: 28))
    }

    /// Escape clears the words and tells the host once, and with no words does nothing more, both times keeping the
    /// keyboard, as Slack's field does; Down asks the host to take the keyboard; other commands are AppKit's.
    @Test func escapeClearsAndKeepsTheFieldAndDownLeavesIt() {
        // Arrange
        let field = Self.field()
        var told: [String] = []
        var left = 0
        field.changed = { told.append($0) }
        field.leaveDown = {
            left += 1
            return true
        }
        field.stringValue = "des"
        let editor = NSTextView()

        // Act
        let escaped = field.control(field, textView: editor, doCommandBy: #selector(NSResponder.cancelOperation(_:)))
        let escapedAgain = field.control(field, textView: editor, doCommandBy: #selector(NSResponder.cancelOperation(_:)))
        let down = field.control(field, textView: editor, doCommandBy: #selector(NSResponder.moveDown(_:)))
        let up = field.control(field, textView: editor, doCommandBy: #selector(NSResponder.moveUp(_:)))

        // Assert
        #expect(escaped && escapedAgain && down && !up)
        #expect(field.stringValue.isEmpty && told == [""] && left == 1)
    }
}
