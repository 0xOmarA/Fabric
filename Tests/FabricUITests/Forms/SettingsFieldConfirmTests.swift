import AppKit
import FabricUI
import SwiftUI
import Testing

/// Settings' name and status are saved on Return or with Save (A6); an assistive tool that confirms the field instead of
/// typing Return must save the same way (rows B19, B20, K12 failed: the confirm sent the field's action, which the field
/// did not have, and nothing was saved or said). Confirm reaches the field three ways: its action sent while it is
/// edited, a client's AXConfirm through the field's cell (as an application out of process reaches it), and the
/// field's own Accessibility method (the in-app driver). Each saves as Return does; an emptied name asks first and saves
/// nothing; leaving the field saves nothing.
@MainActor
struct SettingsFieldConfirmTests {
    /// The name row, as Account Information draws it, confirmed each way.
    @Test func confirmingTheNameSavesAsReturnDoesAndLeavingSavesNothing() async throws {
        // Arrange
        var writes: [String] = []
        let row = PrefsFieldRow(
            AccountFormCopy.name, value: Binding(get: { "Noor Haddad" }, set: { writes.append($0) }), width: 360,
            emptyQuestion: PrefsEmptyQuestion(AccountFormCopy.removeNameQuestion, confirm: AccountFormCopy.removeName))
        let (window, field) = try Self.hosted(row)

        // Act
        let editing = window.makeFirstResponder(field)
        field.setAccessibilityValue("Noor H")
        await Self.turn()
        let sent = field.sendAction(field.action, to: field.target)
        await Self.turn()
        let afterAction = writes
        field.setAccessibilityValue("Noor Ha")
        await Self.turn()
        (field.cell as AnyObject).confirmRequest?("AXConfirm")
        await Self.turn()
        let afterCell = writes
        field.setAccessibilityValue("Noor Had")
        await Self.turn()
        let ownConfirm = field.accessibilityPerformConfirm()
        await Self.turn()
        let afterOwn = writes
        field.setAccessibilityValue("")
        await Self.turn()
        (field.cell as AnyObject).confirmRequest?("AXConfirm")
        await Self.turn()
        let afterEmpty = writes
        field.setAccessibilityValue("A draft")
        await Self.turn()
        let left = window.makeFirstResponder(nil)
        await Self.turn()
        window.close()

        // Assert
        #expect(editing && left)
        #expect(sent)
        #expect(afterAction == ["Noor H"])
        #expect(afterCell == ["Noor H", "Noor Ha"])
        #expect(ownConfirm)
        #expect(afterOwn == ["Noor H", "Noor Ha", "Noor Had"])
        #expect(afterEmpty == afterOwn, "an emptied name asks before it is removed")
        #expect(writes == afterOwn, "leaving the field saved \(writes)")
    }

    /// The status row confirmed through its cell saves, as Return does; an emptied status is saved, clearing it.
    @Test func confirmingTheStatusSavesAsReturnDoes() async throws {
        // Arrange
        var writes: [String] = []
        let row = StatusFieldRow(value: "In a meeting", enabled: true, settings: nil) { writes.append($0) }
        let (window, field) = try Self.hosted(row)

        // Act
        _ = window.makeFirstResponder(field)
        field.setAccessibilityValue("At lunch")
        await Self.turn()
        (field.cell as AnyObject).confirmRequest?("AXConfirm")
        await Self.turn()
        field.setAccessibilityValue("")
        await Self.turn()
        (field.cell as AnyObject).confirmRequest?("AXConfirm")
        await Self.turn()
        window.close()

        // Assert
        #expect(writes == ["At lunch", ""])
    }

    /// `row` in a window at its fitting size, and its text field.
    static func hosted(_ row: some View) throws -> (NSWindow, AccessibleTextField) {
        let host = NSHostingView(rootView: row.frame(width: 496).padding(24))
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 560, height: 300), styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = host
        host.setFrameSize(host.fittingSize)
        host.layoutSubtreeIfNeeded()
        let field = try #require(Self.fields(under: host).first, "no text field")
        return (window, field)
    }

    /// The accessible text fields under `view`, depth first.
    static func fields(under view: NSView) -> [AccessibleTextField] {
        view.subviews.flatMap { subview in [subview as? AccessibleTextField].compactMap(\.self) + fields(under: subview) }
    }

    /// Runs what the main queue holds now.
    static func turn() async {
        await Task { @MainActor in }.value
    }
}

/// The request AppKit sends an element when a client out of process asks it for an action.
@objc
@MainActor
private protocol SettingsClientActionRequest {
    /// `accessibilityPerformAction:`.
    @objc(accessibilityPerformAction:)
    optional func confirmRequest(_ action: String)
}

extension SettingsFieldConfirmTests {
    /// The room and invitation sheets' field (`FormTextBox`), set while it is edited as an outside tool sets it and
    /// confirmed through its cell, does what Return does (its `onReturn`), as Settings' fields do: both are the same
    /// `AccessibleTextField`, whose confirm sends the field's action.
    @Test func aSheetsFieldConfirmedThroughItsCellDoesWhatReturnDoes() async throws {
        // Arrange
        var returned = 0
        let box = FormTextBox(placeholder: "Name")
        box.onReturn = { returned += 1 }
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 420, height: 120), styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = box
        box.frame = CGRect(x: 0, y: 0, width: 400, height: 60)
        box.layoutSubtreeIfNeeded()

        // Act
        let editing = window.makeFirstResponder(box.field)
        (box.field.cell as AnyObject).confirmRequest?("AXConfirm")
        await Self.turn()
        let afterEmptyConfirm = returned
        box.field.cell?.setAccessibilityValue("Design reviews")
        await Self.turn()
        (box.field.cell as AnyObject).confirmRequest?("AXConfirm")
        await Self.turn()
        let typed = box.field.stringValue
        window.close()

        // Assert
        #expect(editing)
        #expect(typed == "Design reviews")
        #expect(afterEmptyConfirm == 1)
        #expect(returned == 2)
    }
}
