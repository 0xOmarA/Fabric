import AppKit
import FabricPlatform
import SwiftUI
import Testing

@testable import FabricUI

/// Rename Device (3.24.3, second audit S11): the device rename is a sheet whose one field takes the focus and holds the
/// device's name, with Save drawn; Save sends the name, waits while a rename or another device action runs instead of
/// dropping the name, and the sheet says why a rename did not take.
@MainActor
@Suite(.serialized)
struct RenameDeviceSheetTests {
    /// Idle: the field has the focus and the name, and Save, pressed as VoiceOver presses it, sends.
    @Test func theFieldTakesTheFocusAndSaveSends() async throws {
        // Arrange
        let application = try #require(AccessibilityElement(NSApplication.shared))
        _ = application.set("AXEnhancedUserInterface", to: NSNumber(value: true))
        defer { _ = application.set("AXEnhancedUserInterface", to: NSNumber(value: false)) }
        let name = RenameSheetName("Travel Phone")
        var saved = 0
        let hosted = Self.host(name: name, busy: false, failure: nil) { saved += 1 }
        defer { hosted.window.contentViewController = nil }
        let field = try #require(Self.fields(in: hosted.view).first)
        let save = try #require(await Self.element(labelled: SessionsCopy.save, in: hosted.window))

        // Act
        let focused = hosted.window.firstResponder === field || hosted.window.firstResponder === field.currentEditor()
        let pressed = save.perform("AXPress")
        await withCheckedContinuation { (resumed: CheckedContinuation<Void, Never>) in
            DispatchQueue.main.async { resumed.resume() }
        }

        // Assert
        #expect(focused)
        #expect(field.stringValue == "Travel Phone")
        #expect(save.enabled)
        #expect(pressed)
        #expect(saved == 1)
    }

    /// Busy: Save waits (disabled) and the typed name stays; a refusal is said in the sheet.
    @Test func saveWaitsWhileBusyAndTheSheetSaysARefusal() async throws {
        // Arrange
        let application = try #require(AccessibilityElement(NSApplication.shared))
        _ = application.set("AXEnhancedUserInterface", to: NSNumber(value: true))
        defer { _ = application.set("AXEnhancedUserInterface", to: NSNumber(value: false)) }
        let name = RenameSheetName("Phone")
        let failure = "Couldn't reach example.org."
        let hosted = Self.host(name: name, busy: true, failure: failure) {}
        defer { hosted.window.contentViewController = nil }

        // Act
        let save = try #require(await Self.element(labelled: SessionsCopy.save, in: hosted.window))
        let texts = Self.texts(in: hosted.window)

        // Assert
        #expect(!save.enabled)
        #expect(Self.fields(in: hosted.view).first?.stringValue == "Phone")
        #expect(texts.contains(failure), "\(texts)")
        #expect(texts.contains(SessionsCopy.renameHelp))
    }

    /// Hosts the sheet's content in a controller on an unshown window, as the verification sheet tests do.
    /// Only the content controller is detached at teardown, so the test posts no window-close notification.
    static func host(name: RenameSheetName, busy: Bool, failure: String?, save: @escaping () -> Void) -> (window: NSWindow, view: NSView) {
        let binding = Binding(get: { name.text }, set: { name.text = $0 })
        let controller = NSHostingController(
            rootView: RenameDeviceSheet(name: binding, busy: busy, failure: failure, save: save, close: {}).frame(width: 520, height: 300))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 520, height: 300), styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentViewController = controller
        window.layoutIfNeeded()
        return (window, controller.view)
    }

    /// The AppKit text fields under `root`, depth first.
    static func fields(in root: NSView) -> [NSTextField] {
        root.subviews.flatMap { [$0].compactMap { $0 as? NSTextField }.filter(\.isEditable) + fields(in: $0) }
    }

    /// The first element of `window` labelled `label`, once SwiftUI built its tree.
    static func element(labelled label: String, in window: NSWindow) async -> AccessibilityElement? {
        guard await VerificationStepsAccessibilityTests.treesBuilt(in: window), let root = window.contentView.flatMap(AccessibilityElement.init) else {
            return nil
        }
        var found: AccessibilityElement?
        SuiteDriverCommands.walk([root], depth: 40) { node in
            if node.element.role == "AXButton", node.element.labels.contains(label) {
                found = node.element
            }
            return found == nil
        }
        return found
    }

    /// Every text of `window` an assistive tool reads.
    static func texts(in window: NSWindow) -> [String] {
        guard let root = window.contentView.flatMap(AccessibilityElement.init) else {
            return []
        }
        var texts: [String] = []
        SuiteDriverCommands.walk([root], depth: 40) { node in
            texts += node.element.labels
            return true
        }
        return texts
    }
}

/// The name the sheet's field edits.
@MainActor
final class RenameSheetName {
    /// The text.
    var text: String

    /// A box holding `text`.
    init(_ text: String) {
        self.text = text
    }
}
