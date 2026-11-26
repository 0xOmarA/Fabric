import AppKit
@testable import FabricComponents
import Testing

/// V3N-6: in a right-to-left window the toolbar's search field draws its query, as it does left to right. The verifier's
/// right-to-left copy showed an empty field (its clear and search glyphs only) while the page said "Results for: notes".
@MainActor
struct ToolbarSearchRightToLeftTests {
    /// The white ink of a field showing `query` in `direction`: its glyph and its query on the purple band.
    static func ink(_ query: String, direction: NSUserInterfaceLayoutDirection) throws -> Int {
        let style = ToolbarSearchStyle(
            font: NSFont.systemFont(ofSize: ToolbarSearchMetrics.font), expandedFont: NSFont.systemFont(ofSize: ToolbarSearchMetrics.expandedFont),
            glyph: NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: nil),
            clearGlyph: NSImage(systemSymbolName: "xmark", accessibilityDescription: nil)
        ) { _ in
            ToolbarSearchPalette(
                band: .systemPurple, query: .white, hint: .white, body: .labelColor, meta: .secondaryLabelColor, clearInk: .white,
                tokenFill: .systemBlue, tokenInk: .white)
        }
        let container = NSView(frame: CGRect(x: 0, y: 0, width: 440, height: 40))
        container.appearance = NSAppearance(named: .darkAqua)
        let field = ToolbarSearchField(style: style, height: 28, identifier: nil)
        field.userInterfaceLayoutDirection = direction
        field.frame = CGRect(x: 10, y: 6, width: 420, height: 28)
        field.stringValue = query
        container.addSubview(field)
        container.layoutSubtreeIfNeeded()
        let bitmap = try #require(container.bitmapImageRepForCachingDisplay(in: container.bounds))
        container.cacheDisplay(in: container.bounds, to: bitmap)
        var white = 0
        for y in 0..<bitmap.pixelsHigh {
            for x in 0..<bitmap.pixelsWide {
                if let colour = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB),
                    colour.redComponent > 0.85, colour.greenComponent > 0.85, colour.blueComponent > 0.85
                {
                    white += 1
                }
            }
        }
        return white
    }

    /// The white ink of a field in a window laid out in `direction`, after `query` was typed into its editor; with
    /// `leave`, after the keyboard moved on to another view, as Return moves it to the results.
    static func typedInk(_ query: String, direction: NSUserInterfaceLayoutDirection, leave: Bool, widened: Bool = false) throws -> Int {
        let style = ToolbarSearchStyle(
            font: NSFont.systemFont(ofSize: ToolbarSearchMetrics.font), expandedFont: NSFont.systemFont(ofSize: ToolbarSearchMetrics.expandedFont),
            glyph: NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: nil),
            clearGlyph: NSImage(systemSymbolName: "xmark", accessibilityDescription: nil)
        ) { _ in
            ToolbarSearchPalette(
                band: .systemPurple, query: .white, hint: .white, body: .labelColor, meta: .secondaryLabelColor, clearInk: .white,
                tokenFill: .systemBlue, tokenInk: .white)
        }
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 440, height: 40), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let container = NSView(frame: CGRect(x: 0, y: 0, width: 440, height: 40))
        container.appearance = NSAppearance(named: .darkAqua)
        container.userInterfaceLayoutDirection = direction
        window.contentView = container
        let field = ToolbarSearchField(style: style, height: 28, identifier: nil)
        field.userInterfaceLayoutDirection = direction
        field.frame = CGRect(x: 10, y: 6, width: 420, height: 28)
        let other = NSButton(frame: CGRect(x: 0, y: 0, width: 4, height: 4))
        container.addSubview(field)
        container.addSubview(other)
        if widened {
            // The suggestions panel widens the field as it takes the keyboard and gives the width back after Return.
            container.frame.size.width = 720
            field.frame = CGRect(x: 10, y: 6, width: 700, height: 28)
        }
        window.makeFirstResponder(field)
        (field.currentEditor() as? NSTextView)?.insertText(query, replacementRange: NSRange(location: NSNotFound, length: 0))
        if widened {
            field.frame = CGRect(x: 10, y: 6, width: 420, height: 28)
            container.frame.size.width = 440
        }
        if leave {
            window.makeFirstResponder(other)
        }
        container.layoutSubtreeIfNeeded()
        let bitmap = try #require(container.bitmapImageRepForCachingDisplay(in: container.bounds))
        container.cacheDisplay(in: container.bounds, to: bitmap)
        var white = 0
        for y in 0..<bitmap.pixelsHigh {
            for x in 0..<bitmap.pixelsWide {
                if let colour = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB),
                    colour.redComponent > 0.85, colour.greenComponent > 0.85, colour.blueComponent > 0.85
                {
                    white += 1
                }
            }
        }
        return white
    }

    /// A query typed into the field draws right to left while the field is edited and after the keyboard leaves it, as
    /// left to right.
    @Test(arguments: [false, true])
    func aTypedQueryDrawsRightToLeft(leave: Bool) throws {
        // Arrange
        let query = "notes for the review"
        let arguments = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)
        UserDefaults.standard.setVolatileDomain(
            arguments.merging(["NSForceRightToLeftWritingDirection": true, "AppleTextDirection": true]) { _, new in new }, forName: UserDefaults.argumentDomain)
        defer { UserDefaults.standard.setVolatileDomain(arguments, forName: UserDefaults.argumentDomain) }

        // Act
        let leftToRight = try Self.typedInk(query, direction: .leftToRight, leave: leave)
        let rightToLeft = try Self.typedInk(query, direction: .rightToLeft, leave: leave)
        let empty = try Self.typedInk("", direction: .rightToLeft, leave: leave)

        // Assert
        #expect(leftToRight > empty + 50, "left to right \(leftToRight), empty \(empty)")
        #expect(rightToLeft > empty + 50, "right to left \(rightToLeft), left to right \(leftToRight), empty \(empty)")
    }

    /// V3N-6 as the copy showed it: the field widens for its suggestions as it takes the keyboard and narrows back after
    /// Return while it keeps it; its editor then lies inside the narrowed field. Fails if the editor keeps the wide
    /// field's width, which put a right-to-left window's right-aligned query past the field's edge, out of sight.
    @Test(arguments: [NSUserInterfaceLayoutDirection.leftToRight, .rightToLeft])
    func theEditorStaysInsideTheFieldAfterItNarrows(direction: NSUserInterfaceLayoutDirection) throws {
        // Arrange
        let style = ToolbarSearchStyle(
            font: NSFont.systemFont(ofSize: ToolbarSearchMetrics.font), expandedFont: NSFont.systemFont(ofSize: ToolbarSearchMetrics.expandedFont),
            glyph: nil, clearGlyph: nil
        ) { _ in
            ToolbarSearchPalette(
                band: .systemPurple, query: .white, hint: .white, body: .labelColor, meta: .secondaryLabelColor, clearInk: .white,
                tokenFill: .systemBlue, tokenInk: .white)
        }
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 720, height: 40), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let container = NSView(frame: CGRect(x: 0, y: 0, width: 720, height: 40))
        container.userInterfaceLayoutDirection = direction
        window.contentView = container
        let field = ToolbarSearchField(style: style, height: 28, identifier: nil)
        field.userInterfaceLayoutDirection = direction
        field.frame = CGRect(x: 10, y: 6, width: 700, height: 28)
        container.addSubview(field)
        window.makeFirstResponder(field)
        (field.currentEditor() as? NSTextView)?.insertText("notes", replacementRange: NSRange(location: NSNotFound, length: 0))

        // Act
        field.frame = CGRect(x: 10, y: 6, width: 420, height: 28)
        container.layoutSubtreeIfNeeded()
        let editor = try #require(field.currentEditor() as? NSTextView)
        let placed = editor.convert(editor.bounds, to: field)

        // Assert
        #expect(placed.minX >= field.bounds.minX - 0.5 && placed.maxX <= field.bounds.maxX + 0.5, "the editor at \(placed) in a field \(field.bounds)")
    }

    /// The same query draws as much ink right to left as left to right, and more than the field without it.
    @Test func theQueryDrawsRightToLeft() throws {
        // Arrange
        let query = "notes for the review"

        // Act
        let leftToRight = try Self.ink(query, direction: .leftToRight)
        let rightToLeft = try Self.ink(query, direction: .rightToLeft)
        let empty = try Self.ink("", direction: .rightToLeft)

        // Assert
        #expect(leftToRight > empty + 50, "left to right \(leftToRight), empty \(empty)")
        #expect(rightToLeft > empty + 50, "right to left \(rightToLeft), left to right \(leftToRight), empty \(empty)")
    }
}
