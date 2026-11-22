import AppKit
import FabricComponents
import Testing

/// A wrapping form field keeps its caret when the keyboard leaves and comes back, instead of selecting the whole draft
/// as a plain text field does (B-95).
@MainActor
struct FormCaretMemoryTests {
    /// The first arrival puts the caret after the text; a later one puts back the caret the field had when it left.
    @Test func theCaretComesBackWhereItWas() throws {
        // Arrange
        _ = NSApplication.shared
        let field = NSTextField(string: "The reason I report this")
        field.frame = CGRect(x: 0, y: 0, width: 240, height: 24)
        let other = NSTextField(string: "")
        other.frame = CGRect(x: 0, y: 30, width: 240, height: 24)
        let root = NSView(frame: CGRect(x: 0, y: 0, width: 240, height: 60))
        root.addSubview(field)
        root.addSubview(other)
        let window = NSWindow(contentRect: root.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = root
        defer { window.close() }
        var memory = FormCaretMemory()
        let length = (field.stringValue as NSString).length

        // Act
        _ = window.makeFirstResponder(field)
        let appKitSelection = field.currentEditor()?.selectedRange
        memory.restore(in: field)
        let first = field.currentEditor()?.selectedRange
        field.currentEditor()?.selectedRange = NSRange(location: 4, length: 0)
        memory.remember(from: field)
        _ = window.makeFirstResponder(other)
        _ = window.makeFirstResponder(field)
        memory.restore(in: field)
        let again = field.currentEditor()?.selectedRange

        // Assert
        #expect(appKitSelection == NSRange(location: 0, length: length))
        #expect(first == NSRange(location: length, length: 0))
        #expect(again == NSRange(location: 4, length: 0))
    }
}
