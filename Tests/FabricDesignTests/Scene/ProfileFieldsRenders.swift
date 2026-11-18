import AppKit
import FabricCore
import FabricPresentation
import FabricTestHarness
import FabricTestScratchTesting
import FabricUI
import Foundation
import SwiftUI
import Testing

/// Account Information's name and status are typed text everyone sees (A6, DESIGN 3.24): they are saved only on Return
/// or with Save, which shows beside the field with Cancel while the text differs from the server's; leaving the field
/// keeps the draft; saving an empty name asks first. Rendered light and dark as 3.24's state rows, and pressed as
/// VoiceOver presses them.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct ProfileFieldsRenders {
    /// The rows' two states render, and Cancel writes nothing and takes Save and Cancel away; Save writes the draft.
    @Test func nameSavesOnlyWithSaveAndCancelPutsTheNameBack() async throws {
        // Arrange
        DrawnTextReader.enable()
        let folder = try DesignRenders.folder(named: "profile-fields")
        let writes = Writes()
        let edited = { Self.nameRow(writes, draft: "Noor H") }
        var outputs: [RenderOutput] = []
        for appearance in [FabricTestHarness.DesignAppearance.light, .dark] {
            outputs.append(try SecurityRender.render(Self.column(edited()), surface: "s24", state: "name-or-status-edited-not-saved", appearance: appearance, into: folder))
        }
        let cancelling = Self.hosted(Self.column(edited()))
        let saving = Self.hosted(Self.column(edited()))

        // Act
        let drawn = RenderedText.texts(in: outputs[0].sidecar)
        let cancelled = SwiftUIElements.press(PrefsDraftCopy.cancel, in: cancelling.host)
        await SwiftUIElements.mainQueueTurn()
        let afterCancel = SwiftUIElements.labels(in: cancelling.host)
        let writesAfterCancel = writes.values
        let saved = SwiftUIElements.press(PrefsDraftCopy.save, in: saving.host)
        await SwiftUIElements.mainQueueTurn()
        cancelling.window.close()
        saving.window.close()

        // Assert
        #expect(RenderedText.contains(PrefsDraftCopy.save, in: drawn) && RenderedText.contains(PrefsDraftCopy.cancel, in: drawn), "\(drawn)")
        #expect(cancelled && saved)
        #expect(writesAfterCancel.isEmpty)
        #expect(!afterCancel.contains(PrefsDraftCopy.save), "\(afterCancel)")
        #expect(writes.values == ["Noor H"])
    }

    /// Saving an emptied name asks "Remove your display name? People will see your user ID instead." and writes
    /// nothing; Remove writes the empty name; the question's Cancel writes nothing.
    @Test func anEmptiedNameAsksBeforeItIsRemoved() async throws {
        // Arrange
        DrawnTextReader.enable()
        let folder = try DesignRenders.folder(named: "profile-fields")
        let writes = Writes()
        let row = Self.hosted(Self.column(Self.nameRow(writes, draft: "")))
        let declining = Self.hosted(Self.column(Self.nameRow(writes, draft: "")))

        // Act
        let asked = SwiftUIElements.press(PrefsDraftCopy.save, in: row.host)
        await SwiftUIElements.mainQueueTurn()
        row.host.layoutSubtreeIfNeeded()
        let question = SwiftUIElements.labels(in: row.host)
        let writesWhileAsking = writes.values
        var outputs: [RenderOutput] = []
        for appearance in [FabricTestHarness.DesignAppearance.light, .dark] {
            row.window.appearance = NSAppearance(named: appearance == .light ? .aqua : .darkAqua)
            let size = row.host.fittingSize
            row.window.setContentSize(size)
            let key = try RenderKey(
                surface: "s24", state: "removing-the-display-name", appearance: appearance,
                size: DesignSize(width: Int(size.width.rounded(.up)), height: Int(size.height.rounded(.up))))
            outputs.append(try WindowRenderer.render(row.window, RenderRequest(key: key), into: folder))
        }
        _ = SwiftUIElements.press(PrefsDraftCopy.save, in: declining.host)
        await SwiftUIElements.mainQueueTurn()
        let declined = SwiftUIElements.press(PrefsDraftCopy.cancel, in: declining.host)
        await SwiftUIElements.mainQueueTurn()
        let writesAfterDecline = writes.values
        let removed = SwiftUIElements.press(AccountFormCopy.removeName, in: row.host)
        await SwiftUIElements.mainQueueTurn()
        row.window.close()
        declining.window.close()

        // Assert
        #expect(asked && declined && removed)
        #expect(question.contains(AccountFormCopy.removeNameQuestion), "\(question)")
        #expect(RenderedText.contains(AccountFormCopy.removeNameQuestion, in: RenderedText.texts(in: outputs[0].sidecar)))
        #expect(writesWhileAsking.isEmpty)
        #expect(writesAfterDecline.isEmpty)
        #expect(writes.values == [""])
    }

    /// The status saves with Save as the name does, and an emptied status clears it without a question.
    @Test func statusSavesWithSaveAndAnEmptyOneClearsIt() async throws {
        // Arrange
        DrawnTextReader.enable()
        let writes = Writes()
        let edited = Self.hosted(Self.column(StatusFieldRow(value: "In a meeting", enabled: true, settings: nil, draft: "At lunch") { writes.values.append($0) }))
        let emptied = Self.hosted(Self.column(StatusFieldRow(value: "In a meeting", enabled: true, settings: nil, draft: "") { writes.values.append($0) }))
        let unchanged = Self.hosted(Self.column(StatusFieldRow(value: "In a meeting", enabled: true, settings: nil) { writes.values.append($0) }))

        // Act
        let shownUnchanged = SwiftUIElements.labels(in: unchanged.host)
        let saved = SwiftUIElements.press(PrefsDraftCopy.save, in: edited.host)
        await SwiftUIElements.mainQueueTurn()
        let cleared = SwiftUIElements.press(PrefsDraftCopy.save, in: emptied.host)
        await SwiftUIElements.mainQueueTurn()
        for window in [edited.window, emptied.window, unchanged.window] {
            window.close()
        }

        // Assert
        #expect(!shownUnchanged.contains(PrefsDraftCopy.save), "\(shownUnchanged)")
        #expect(saved && cleared)
        #expect(writes.values == ["At lunch", ""])
    }

    /// Leaving the name field with a draft writes nothing and keeps Save and Cancel.
    @Test func leavingTheFieldKeepsTheDraft() async throws {
        // Arrange
        DrawnTextReader.enable()
        let writes = Writes()
        let row = Self.hosted(Self.column(Self.nameRow(writes, draft: "Noor H")))
        let field = try #require(Self.textFields(under: row.host).first, "no name field")

        // Act
        let focused = row.window.makeFirstResponder(field)
        await SwiftUIElements.mainQueueTurn()
        let left = row.window.makeFirstResponder(nil)
        await SwiftUIElements.mainQueueTurn()
        let shown = SwiftUIElements.labels(in: row.host)
        row.window.close()

        // Assert
        #expect(focused && left)
        #expect(writes.values.isEmpty)
        #expect(shown.contains(PrefsDraftCopy.save), "\(shown)")
    }

    /// The name row as Account Information draws it, writing into `writes`, started with `draft`.
    static func nameRow(_ writes: Writes, draft: String) -> PrefsFieldRow {
        PrefsFieldRow(
            AccountFormCopy.name, value: Binding(get: { "Noor Haddad" }, set: { writes.values.append($0) }), width: 360,
            emptyQuestion: PrefsEmptyQuestion(AccountFormCopy.removeNameQuestion, confirm: AccountFormCopy.removeName), draft: draft)
    }

    /// `row` in the 496 pt measure on `cardBackground`.
    static func column(_ row: some View) -> some View {
        row.frame(width: PreferencesRows.measure, alignment: .leading).padding(24).background(Color(nsColor: FabricColor.color(.fixed(.cardBackground))))
    }

    /// `view` in a titled window at its fitting size, laid out.
    static func hosted(_ view: some View) -> (host: NSView, window: NSWindow) {
        let host = NSHostingView(rootView: view)
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 560, height: 300), styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = host
        host.setFrameSize(host.fittingSize)
        host.layoutSubtreeIfNeeded()
        return (host, window)
    }

    /// The text fields under `view`, depth first.
    static func textFields(under view: NSView) -> [NSTextField] {
        view.subviews.flatMap { subview in [subview as? NSTextField].compactMap(\.self).filter(\.isEditable) + textFields(under: subview) }
    }
}

/// The values a row wrote, in order.
@MainActor
final class Writes {
    /// The values.
    var values: [String] = []
}
