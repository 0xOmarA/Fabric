import AppKit
import FabricComponents
import Testing

/// Native accessibility edits reach the independent kit's real editor and preserve the field's role and focus policy.
@MainActor
struct AccessibleNativeFieldTests {
    /// Out-of-band input reaches the same delegate as ordinary editing, and oversized secure input is refused.
    @Test(arguments: ComponentGalleryAppearance.allCases, [false, true])
    func editableFieldsDeliverClientTextAndApplySecureLimits(appearance: ComponentGalleryAppearance, secure: Bool) throws {
        // Arrange
        let size = CGSize(width: 160, height: 30)
        let field: NSTextField = secure ? AccessibleSecureFieldView() : AccessibleTextFieldView()
        var values: [String] = []
        var refused: [RefusedEntry] = []
        let editor = TextFieldEditor(TextFieldCallbacks(changed: { values.append($0) }, focusChanged: { _ in }))
        if let protected = field as? AccessibleSecureFieldView {
            protected.entryLimit = EntryLimit(characters: 6) { refused.append($0) }
        }
        editor.configureChrome(for: field, font: .systemFont(ofSize: 14), ink: .black, placeholder: ("Entry", .gray))
        editor.install(on: field, label: "Entry", value: "", sendsCommands: false)

        // Act
        field.setAccessibilityValue("one")
        field.setAccessibilitySelectedText("2")
        if secure {
            field.setAccessibilityValue("too long")
        }
        let bitmap = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in field })

        // Assert
        #expect(values == ["one", "one2"] && field.stringValue == "one2")
        #expect(refused == (secure ? [.tooLong(characters: 8)] : []))
        #expect(field.cell?.accessibilityLabel() == "Entry" && bitmap.pixelsWide == 320)
    }

    /// A field takes initial focus on attachment only when that placement requests it.
    @Test func onlyTheRequestingFieldTakesInitialFocusOnAttachment() {
        // Arrange
        let window = FocusProbeWindow(contentRect: CGRect(x: 0, y: 0, width: 200, height: 80), styleMask: [.titled],
                                      backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        let root = NSView(frame: CGRect(x: 0, y: 0, width: 200, height: 80))
        let ordinary = AccessibleTextFieldView()
        let requested = AccessibleTextFieldView()
        requested.requestsInitialEditorFocus = true
        window.contentView = root

        // Act
        root.addSubview(ordinary)
        root.addSubview(requested)
        root.layoutSubtreeIfNeeded()
        let requestedViews = window.focusRequests.compactMap { $0 as? AccessibleTextFieldView }
        window.close()

        // Assert
        #expect(requestedViews.count == 1 && requestedViews.first === requested)
    }
}

/// Records AppKit focus requests without bringing the window to the front.
@MainActor
private final class FocusProbeWindow: NSWindow {
    /// The responders the placements asked AppKit to focus.
    private(set) var focusRequests: [NSResponder] = []

    /// Records the target without changing the visible application's keyboard focus.
    override func makeFirstResponder(_ responder: NSResponder?) -> Bool {
        if let responder {
            focusRequests.append(responder)
        }
        return true
    }
}
