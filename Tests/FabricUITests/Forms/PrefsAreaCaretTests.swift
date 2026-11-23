import AppKit
import SwiftUI
import Testing

@testable import FabricUI

/// The Settings text area keeps its caret when the keyboard leaves and comes back (B-95), as hosted in a window.
@MainActor
struct PrefsAreaCaretTests {
    /// Type, move the caret, Tab to another field and Shift-Tab back: the caret is where it was, nothing selected. Keyboard
    /// navigation selects a field's text after it takes the keyboard (`selectText`), which the area must not do.
    @Test func theHostedAreaKeepsItsCaret() throws {
        // Arrange
        _ = NSApplication.shared
        let text = Text_()
        let area = PrefsTextArea("Keywords", text: Binding(get: { text.value }, set: { text.value = $0 }), lines: 1, maxLines: 4)
        let host = NSHostingView(rootView: area.frame(width: 300))
        let other = NSTextField(string: "")
        let root = NSView(frame: CGRect(x: 0, y: 0, width: 320, height: 140))
        host.frame = CGRect(x: 0, y: 40, width: 320, height: 100)
        other.frame = CGRect(x: 0, y: 0, width: 200, height: 24)
        root.addSubview(host)
        root.addSubview(other)
        let window = NSWindow(contentRect: root.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = root
        window.autorecalculatesKeyViewLoop = true
        defer { window.close() }
        host.layoutSubtreeIfNeeded()
        let field = try #require(Self.descendants(of: host).compactMap { $0 as? PrefsAreaField }.first)

        // Act
        _ = window.makeFirstResponder(field)
        field.currentEditor()?.insertText("planning budget")
        field.currentEditor()?.selectedRange = NSRange(location: 4, length: 0)
        window.selectKeyView(following: field)
        let away = window.firstResponder === other.currentEditor()
        host.layoutSubtreeIfNeeded()
        window.selectKeyView(preceding: other)
        let returned = window.firstResponder === field.currentEditor()
        let back = field.currentEditor()?.selectedRange

        // Assert
        #expect(away && returned)
        #expect(field.stringValue == "planning budget")
        #expect(back == NSRange(location: 4, length: 0), "\(String(describing: back))")
    }

    /// Tab in a pane whose only text field is the area (Notifications' Keywords) comes back to the area itself: the
    /// caret stays where it was, nothing selected, so the next key types at the caret instead of replacing the text.
    @Test func tabInTheOnlyFieldKeepsItsCaret() throws {
        // Arrange
        _ = NSApplication.shared
        let text = Text_()
        let area = PrefsTextArea("Keywords", text: Binding(get: { text.value }, set: { text.value = $0 }), lines: 1, maxLines: 4)
        let host = NSHostingView(rootView: area.frame(width: 300))
        host.frame = CGRect(x: 0, y: 0, width: 320, height: 100)
        let window = NSWindow(contentRect: host.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.autorecalculatesKeyViewLoop = true
        defer { window.close() }
        host.layoutSubtreeIfNeeded()
        let field = try #require(Self.descendants(of: host).compactMap { $0 as? PrefsAreaField }.first)

        // Act
        _ = window.makeFirstResponder(field)
        field.currentEditor()?.insertText("planning budget")
        field.currentEditor()?.selectedRange = NSRange(location: 12, length: 0)
        (field.currentEditor() as? NSTextView)?.insertTab(nil)
        let kept = window.firstResponder === field.currentEditor()
        let back = field.currentEditor()?.selectedRange

        // Assert
        #expect(kept)
        #expect(field.stringValue == "planning budget")
        #expect(back == NSRange(location: 12, length: 0), "\(String(describing: back))")
    }

    /// Every view under `root`, depth first.
    private static func descendants(of root: NSView) -> [NSView] {
        root.subviews.flatMap { [$0] + descendants(of: $0) }
    }

    /// The area's text, kept outside the view.
    @MainActor final class Text_ {
        /// The text.
        var value = ""
    }
}
