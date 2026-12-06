import AppKit
import FabricComponents
import FabricUI
import SwiftUI
import Testing

/// Every plain text field and text view Fabric draws, typed as an assistive application types out of process (VoiceOver's
/// typing, Voice Control, dictation, a password manager): the client reaches the element the field's parent lists for it
/// (a field's cell for most AppKit fields, the text view itself for a text view) and either sets its value or, with the
/// field focused, inserts text at its selection. Both must reach what the form holds, as typing does; a value set on the
/// field object itself (`setAccessibilityValue`) is not what such a client sends and proves nothing here.
@MainActor
struct ClientTypingTests {
    /// What a form heard from its field: each text it was told of.
    final class Heard: NSObject, NSTextFieldDelegate, NSSearchFieldDelegate {
        /// The texts, in order.
        var texts: [String] = []

        /// A change the field reports.
        func controlTextDidChange(_ notification: Notification) {
            texts.append((notification.object as? NSTextField)?.stringValue ?? "?")
        }
    }

    /// A string a SwiftUI binding writes into.
    final class Box {
        /// The text.
        var text = ""
    }

    /// What one client typing left behind.
    struct Typed: Equatable, CustomStringConvertible {
        /// Whether the client was told it may insert at the selection.
        var insertable: Bool
        /// The form's text after the client set the value "Design".
        var byValue: String
        /// The form's text after the client cleared the value, focused the field and inserted "Des", then "ign".
        var byInsertion: String

        /// What a working field leaves.
        static let working = Typed(insertable: true, byValue: "Design", byInsertion: "Design")

        var description: String {
            "insertable \(insertable), by value “\(byValue)”, by insertion “\(byInsertion)”"
        }
    }

    /// A window holding `view`, off screen and never ordered in.
    static func window(holding view: NSView, size: CGSize = CGSize(width: 320, height: 80)) -> NSWindow {
        let window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        let content = NSView(frame: CGRect(origin: .zero, size: size))
        window.contentView = content
        view.frame = CGRect(x: 10, y: 10, width: size.width - 20, height: min(view.frame.height > 0 ? view.frame.height : 28, size.height - 20))
        content.addSubview(view)
        window.layoutIfNeeded()
        return window
    }

    /// The element an outside client gets for `view`: the object found under `root`'s accessibility tree that is the
    /// view or its cell.
    static func element(for view: NSView, under root: NSView) -> AnyObject? {
        let wanted: [AnyObject] = [view, (view as? NSControl)?.cell].compactMap(\.self)
        var queue: [AnyObject] = [root]
        var seen = 0
        while !queue.isEmpty, seen < 2_000 {
            let next = queue.removeFirst()
            seen += 1
            if wanted.contains(where: { $0 === next }), next !== root {
                return next
            }
            // The children as AppKit's server reads them for a client (`accessibilityAttributeValue:`), so a field's cell
            // is found where the client finds it.
            let children = ClientRequests.value(next, "AXChildren") as? [Any] ?? []
            queue += children.map { $0 as AnyObject }
        }
        return nil
    }

    /// Types into `field`, found under `root` in `window`, as a client does, reading the form's text with `read`.
    static func typeAsClient(into field: NSView, under root: NSView, in window: NSWindow, read: () -> String) throws -> Typed {
        let element = try #require(element(for: field, under: root), "no element under the window is \(Swift.type(of: field)) or its cell")
        let insertable = ClientRequests.settable(element, "AXSelectedText")
        ClientRequests.set(element, "Design", "AXValue")
        let byValue = read()
        ClientRequests.set(element, "", "AXValue")
        window.makeFirstResponder(field)
        ClientRequests.set(element, "Des", "AXSelectedText")
        ClientRequests.set(element, "ign", "AXSelectedText")
        let byInsertion = read()
        return Typed(insertable: insertable, byValue: byValue, byInsertion: byInsertion)
    }

    /// A form's text field (`AccessibleTextField`: a sheet's name, a page's search, the people field's input).
    @Test func accessibleTextField() throws {
        // Arrange
        let heard = Heard()
        let field = AccessibleTextField(string: "")
        field.isEditable = true
        field.delegate = heard
        let window = Self.window(holding: field)
        defer { window.close() }

        // Act
        let typed = try Self.typeAsClient(into: field, under: try #require(window.contentView), in: window) { heard.texts.last ?? "" }

        // Assert
        #expect(typed == .working, "\(typed)")
        #expect(field.stringValue == "Design")
    }

    /// A form's text box (`FormTextBox`: Create a Room's name, Browse Public Rooms' search): the box's `onChange`.
    @Test func formTextBox() throws {
        // Arrange
        let box = FormTextBox(placeholder: "Name")
        var edits: [String] = []
        box.onChange = { edits.append($0) }
        box.frame = CGRect(x: 0, y: 0, width: 300, height: 46)
        let window = Self.window(holding: box)
        defer { window.close() }

        // Act
        let typed = try Self.typeAsClient(into: box.field, under: try #require(window.contentView), in: window) { edits.last ?? "" }

        // Assert
        #expect(typed == .working, "\(typed)")
        #expect(box.text == "Design")
    }

    /// A set-up page's text field (`SetupTextInput`: the server, the user name).
    @Test func setupTextInput() throws {
        // Arrange
        let heard = Heard()
        let field = SetupTextInput()
        field.isEditable = true
        field.delegate = heard
        let window = Self.window(holding: field)
        defer { window.close() }

        // Act
        let typed = try Self.typeAsClient(into: field, under: try #require(window.contentView), in: window) { heard.texts.last ?? "" }

        // Assert
        #expect(typed == .working, "\(typed)")
    }

    /// The emoji picker's search field, the message boxes' and the reactions' (`AccessibleTextField`).
    @Test func emojiPickerSearchField() throws {
        // Arrange
        let heard = Heard()
        let field = AccessibleTextField(string: "")
        field.isEditable = true
        field.delegate = heard
        let window = Self.window(holding: field)
        defer { window.close() }

        // Act
        let typed = try Self.typeAsClient(into: field, under: try #require(window.contentView), in: window) { heard.texts.last ?? "" }

        // Assert
        #expect(typed == .working, "\(typed)")
    }

    /// The toolbar's search field (`BandSearchField`).
    @Test func toolbarSearchField() throws {
        // Arrange
        let heard = Heard()
        let field = BandSearchField()
        field.delegate = heard
        let window = Self.window(holding: field)
        defer { window.close() }

        // Act
        let typed = try Self.typeAsClient(into: field, under: try #require(window.contentView), in: window) { heard.texts.last ?? "" }

        // Assert
        #expect(typed == .working, "\(typed)")
    }

    /// The members page's find field (`DetailsFindField`).
    @Test func membersFindField() throws {
        // Arrange
        let heard = Heard()
        let field = DetailsFindField()
        field.delegate = heard
        let window = Self.window(holding: field)
        defer { window.close() }

        // Act
        let typed = try Self.typeAsClient(into: field, under: try #require(window.contentView), in: window) { heard.texts.last ?? "" }

        // Assert
        #expect(typed == .working, "\(typed)")
    }

    /// The message box (`ComposerTextView`): its controller hears every change, so Send sends what the box shows.
    @Test func messageBox() throws {
        // Arrange
        let harness = ComposerHarness()
        harness.view.frame = CGRect(x: 0, y: 0, width: 300, height: 40)
        let window = Self.window(holding: harness.view)
        defer { window.close() }
        var commits: [Int] = []

        // Act
        let typed = try Self.typeAsClient(into: harness.view, under: try #require(window.contentView), in: window) {
            harness.endEvent()
            commits.append(harness.actions.commits)
            return harness.view.string
        }

        // Assert
        #expect(typed == .working, "\(typed)")
        #expect(commits.count == 2 && commits[1] >= commits[0] + 2, "the controller heard \(commits)")
    }

    /// A Settings text field (`PrefsTextInput`: a display name, a status, a device's name).
    @Test func settingsTextInput() throws {
        // Arrange
        let box = Box()
        let binding = Binding(get: { box.text }, set: { box.text = $0 })
        let host = NSHostingView(rootView: PrefsTextInput("Display name", text: binding).frame(width: 300))
        host.frame = CGRect(x: 0, y: 0, width: 300, height: 40)
        let window = Self.window(holding: host)
        defer { window.close() }
        host.layoutSubtreeIfNeeded()
        let field = try #require(AccessibilityValueTests.views(NSTextField.self, under: host).first, "no AppKit field in the input")

        // Act
        let typed = try Self.typeAsClient(into: field, under: host, in: window) { box.text }

        // Assert
        #expect(typed == .working, "\(typed)")
    }

    /// A Settings text area (`PrefsTextArea`: the keywords, a report's reason).
    @Test func settingsTextArea() throws {
        // Arrange
        let box = Box()
        let binding = Binding(get: { box.text }, set: { box.text = $0 })
        let host = NSHostingView(rootView: PrefsTextArea("Keywords", text: binding).frame(width: 300))
        host.frame = CGRect(x: 0, y: 0, width: 300, height: 60)
        let window = Self.window(holding: host, size: CGSize(width: 320, height: 100))
        defer { window.close() }
        host.layoutSubtreeIfNeeded()
        let field = try #require(
            AccessibilityValueTests.views(NSTextField.self, under: host).first ?? AccessibilityValueTests.views(NSTextView.self, under: host).first,
            "no AppKit text in the area")

        // Act
        let typed = try Self.typeAsClient(into: field, under: host, in: window) { box.text }

        // Assert
        #expect(typed == .working, "\(typed) (\(Swift.type(of: field)))")
    }
}
