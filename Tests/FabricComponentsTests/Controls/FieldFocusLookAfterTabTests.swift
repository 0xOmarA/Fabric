import AppKit
@testable import FabricComponents
import Testing

/// Tab in a window whose only text field is the field itself (the Report sheet's reason, Notifications' Keywords) hands
/// the keyboard back to it: the field's form must hear that it has the keyboard, so its chrome keeps the focus look
/// (B-95: after Tab no control of the Report sheet showed the keyboard while what was typed still went into the reason).
@MainActor
struct FieldFocusLookAfterTabTests {
    /// Mistake: the field says it gave the keyboard away after AppKit already gave it back.
    @Test(arguments: [false, true])
    func tabBackToTheOnlyFieldKeepsItsFocusLook(secure: Bool) throws {
        // Arrange
        _ = NSApplication.shared
        let field: NSTextField = secure ? AccessibleSecureFieldView() : AccessibleTextFieldView()
        var heard: [Bool] = []
        let editor = TextFieldEditor(TextFieldCallbacks(changed: { _ in }, focusChanged: { heard.append($0) }))
        editor.install(on: field, label: "Reason", value: "", sendsCommands: false)
        field.frame = CGRect(x: 10, y: 10, width: 240, height: 24)
        let root = NSView(frame: CGRect(x: 0, y: 0, width: 260, height: 44))
        root.addSubview(field)
        let window = NSWindow(contentRect: root.frame, styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = root
        window.autorecalculatesKeyViewLoop = true
        defer { window.close() }
        _ = window.makeFirstResponder(field)
        field.currentEditor()?.insertText("Selling watches")

        // Act
        (field.currentEditor() as? NSTextView)?.insertTab(nil)
        let kept = window.firstResponder === field.currentEditor()

        // Assert
        #expect(kept, "the keyboard comes back to the only field")
        #expect(heard.last == true, "the form hears the field has the keyboard: \(heard)")
    }
}
