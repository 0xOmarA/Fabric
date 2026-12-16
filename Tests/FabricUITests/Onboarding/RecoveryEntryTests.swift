import AppKit
import FabricStrings
import FabricTestViews
import FabricUI
import SwiftUI
import Testing

/// The recovery key fields take a recovery key or a passphrase and nothing larger (the owner's report of 2026-11-13: an
/// exported keys file pasted into "Enter your recovery key" froze the app). A paste goes through the field editor as a
/// person's ⌘V does (`readSelection(from:)` on a pasteboard of the test's own, never the general one): one larger than
/// `EntryLimit.recoveryCharacters` never reaches the field, so nothing lays out or scans megabytes, and the page says
/// what it got: an exported keys file, which goes to Import Keys, or a paste far longer than a key.
@MainActor
struct RecoveryEntryTests {
    /// A text of `count` characters.
    static func text(_ count: Int) -> String {
        String(repeating: "A", count: count)
    }

    /// An exported keys file as the spec's "Key exports" writes one, about `count` characters long.
    static func exportedKeys(_ count: Int) -> String {
        "-----BEGIN MEGOLM SESSION DATA-----\n" + String(repeating: "QUJD", count: max(count / 4, 1)) + "\n-----END MEGOLM SESSION DATA-----\n"
    }

    /// First run on Enter Your Recovery Key, in a window, its field editing.
    static func recoveryPage() throws -> (FirstRunController, NSWindow, AccessibleSecureField, NSTextView) {
        let plan = FirstRunPlan(user: "@noor:example.org", hasIdentityWithOtherDevices: true, hasRecovery: true)
        let controller = FirstRunController(plan: plan, appIcon: nil, options: .fixed(.standard))
        controller.perform(.verifyWithRecoveryKey)
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 720, height: 640), styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentViewController = controller
        controller.view.layoutSubtreeIfNeeded()
        let field = try #require(TestViews.descendants(AccessibleSecureField.self, of: controller.view).first, "no secure field")
        window.makeFirstResponder(field)
        let editor = try #require(field.currentEditor() as? NSTextView, "the field is not being edited")
        return (controller, window, field, editor)
    }

    /// Pastes `text` into `editor` as ⌘V does, from a pasteboard of its own.
    static func paste(_ text: String, into editor: NSTextView) {
        let board = NSPasteboard(name: NSPasteboard.Name("fabric.test.recovery.\(UUID().uuidString)"))
        board.clearContents()
        board.setString(text, forType: .string)
        _ = editor.readSelection(from: board)
        board.releaseGlobally()
    }

    /// The refusal the first-run page shows under its field, if any.
    static func refusal(on page: SetupPage) -> String? {
        page.parts.lazy.compactMap { part -> String? in
            if case .notice(.refusal(let sentence)) = part { sentence } else { nil }
        }.first
    }

    /// Five megabytes pasted into first run's recovery key field never reach it: the field and its editor stay empty,
    /// Continue stays off, and the page says the paste was far longer than a key.
    @Test func aFiveMegabytePasteIntoFirstRunsRecoveryFieldIsNotTakenAndIsNamed() throws {
        // Arrange
        let (controller, window, field, editor) = try Self.recoveryPage()
        let huge = Self.text(5_000_000)

        // Act
        Self.paste(huge, into: editor)
        let page = controller.page
        window.close()

        // Assert
        #expect(field.stringValue.isEmpty)
        #expect(editor.string.isEmpty)
        #expect(Self.refusal(on: page) == L10n.recoveryEntryTooLong(count: 5_000_000))
        #expect(page.title == L10n.firstRunRecoveryTitle())
    }

    /// An exported keys file pasted into first run's recovery key field is named for what it is, with where it goes;
    /// one short enough to fit is not sent as a key when Continue is pressed, and the page says the same. The page's
    /// handler records every call: Continue hands the key over within `perform`, so once it returned, a key that was
    /// sent is in the record (2026-11-15 audit, B12: the page had no handler, so a send could not be seen).
    @Test func anExportedKeysFileIsNamedAndNeverSentAsAKey() throws {
        // Arrange
        let (controller, window, _, editor) = try Self.recoveryPage()
        let handler = RecordingFirstRun()
        controller.handler = handler

        // Act
        Self.paste(Self.exportedKeys(40_000), into: editor)
        let large = Self.refusal(on: controller.page)
        editor.selectAll(nil)
        Self.paste(Self.exportedKeys(200), into: editor)
        controller.perform(.submitRecoveryKey)
        let small = controller.page
        window.close()

        // Assert
        #expect(large == L10n.recoveryEntryExportedKeys())
        #expect(Self.refusal(on: small) == L10n.recoveryEntryExportedKeys())
        #expect(!small.parts.contains(.notice(.status(L10n.firstRunRecoveryChecking()))))
        #expect(handler.calls.isEmpty, "the exported keys file was not sent as a key")
    }

    /// The control of the test above: a recovery key pasted the same way and Continue pressed the same way reaches the
    /// handler once, so the empty record above means nothing was sent, not that nothing could be seen.
    @Test func aRecoveryKeyPastedTheSameWayIsSent() throws {
        // Arrange
        let (controller, window, _, editor) = try Self.recoveryPage()
        let handler = RecordingFirstRun()
        controller.handler = handler

        // Act
        Self.paste("EsT1 ABCD EFGH JKLM NPQR STUV WXYZ abcd efgh ijkm nopq rstu", into: editor)
        controller.perform(.submitRecoveryKey)
        let page = controller.page
        window.close()

        // Assert
        #expect(handler.calls == ["enterRecovery"])
        #expect(page.parts.contains(.notice(.status(L10n.firstRunRecoveryChecking()))))
    }

    /// A recovery key and a passphrase still fit: 59 characters with the key's spaces, and a long sentence.
    @Test func aRecoveryKeyAndAPassphraseStillFit() throws {
        // Arrange
        let (controller, window, field, editor) = try Self.recoveryPage()
        let key = "EsT1 ABCD EFGH JKLM NPQR STUV WXYZ abcd efgh ijkm nopq rstu"

        // Act
        Self.paste(key, into: editor)
        let taken = editor.string
        let refused = Self.refusal(on: controller.page)
        window.close()

        // Assert
        #expect(taken == key)
        #expect(field.stringValue == key || editor.string == key)
        #expect(refused == nil)
    }

    /// Settings › Privacy & Security › Enter Recovery Key…'s field takes at most the same: five megabytes pasted never
    /// reach its binding, and its limit hears what was refused.
    @Test func settingsRecoveryFieldRefusesALargePasteAndNamesAnExportedKeysFile() throws {
        // Arrange
        final class Box {
            var text = ""
            var refused: [RefusedEntry] = []
        }
        let box = Box()
        let binding = Binding(get: { box.text }, set: { box.text = $0 })
        let limit = EntryLimit(characters: EntryLimit.recoveryCharacters) { box.refused.append($0) }
        let host = NSHostingView(rootView: PrefsSecureInput("Recovery key", text: binding, content: .password, limit: limit).frame(width: 300))
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 320, height: 80), styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = host
        host.setFrameSize(CGSize(width: 320, height: 80))
        host.layoutSubtreeIfNeeded()
        let field = try #require(TestViews.descendants(AccessibleSecureField.self, of: host).first, "no secure field")
        window.makeFirstResponder(field)
        let editor = try #require(field.currentEditor() as? NSTextView, "the field is not being edited")

        // Act
        Self.paste(Self.text(5_000_000), into: editor)
        Self.paste(Self.exportedKeys(40_000), into: editor)
        window.close()

        // Assert
        #expect(box.text.isEmpty)
        #expect(editor.string.isEmpty)
        #expect(box.refused.first == .tooLong(characters: 5_000_000))
        #expect(box.refused.count == 2)
        if case .exportedKeys? = box.refused.last {} else { Issue.record("the exported keys file was not recognised: \(box.refused.last.map(String.init(describing:)) ?? "nothing")") }
    }

    /// The Settings sheet says the same under its field: an exported keys file typed or refused is named, with where it
    /// goes, and an ordinary key says nothing.
    @Test func settingsSheetNamesAnExportedKeysFile() {
        // Arrange
        let file = Self.exportedKeys(200)

        // Act
        let typed = SecurityInputSheetView.refusal(nil, secret: file)
        let pasted = SecurityInputSheetView.refusal(.tooLong(characters: 9_000), secret: "")
        let plain = SecurityInputSheetView.refusal(nil, secret: "EsT1 ABCD EFGH")

        // Assert
        #expect(typed == L10n.recoveryEntryExportedKeys())
        #expect(pasted == L10n.recoveryEntryTooLong(count: 9_000))
        #expect(plain == nil)
    }
}
