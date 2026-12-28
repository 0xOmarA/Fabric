import AppKit
import FabricUI
import Foundation
import Testing

/// Pasting the same files again (L4): a pasteboard's content makes its chip once while the chip is there, and again once
/// the chip was removed or sent, where before a second paste of the same content did nothing and said nothing.
@MainActor
struct ComposerPastedAgainTests {
    static let file = URL(filePath: "/Users/someone/Pictures/beach.jpg")

    @Test(arguments: [true, false])
    func undoBelongsToTheNewDraftEvenWhenItsLastEditEmptiedTheBox(file: Bool) async throws {
        let fixture = ComposerControllerFixture()
        let editor = fixture.controller
        fixture.type("Already sent")
        fixture.pressReturn()
        await editor.sendsSettled()
        #expect(editor.undoableTextSend != nil)
        if file {
            editor.attach([.file(Self.file)])
            editor.removeAttachment(at: 0)
        } else {
            editor.textView.paste(.plain("Next"), changeCount: 1)
            editor.textView.setSelectedRange(NSRange(location: 0, length: 4))
            fixture.pressBackspace()
        }
        #expect(editor.textView.string.isEmpty && editor.attachments.isEmpty)
        #expect(editor.undoableTextSend == nil)
        let undo = try #require(editor.textView.undoManager)
        undo.undo()
        if file { #expect(editor.attachments == [.file(Self.file)]) }
        else { #expect(editor.textView.string == "Next") }
    }

    @Test func undoRestoresAFileAtItsPositionAndLeavesCaptionEditingAlone() throws {
        let fixture = ComposerControllerFixture()
        let editor = fixture.controller
        let undo = try #require(editor.textView.undoManager)
        let files: [ComposerAttachment] = [.file(Self.file), .image(Data([1, 2]), typeIdentifier: "public.png")]
        fixture.type("Before")
        editor.composer(editor.textView, didPasteAttachments: files, changeCount: 17)
        editor.removeAttachment(at: 0)
        fixture.type(" after")
        undo.undo()
        #expect(editor.textView.string == "Before" && editor.attachments == [files[1]])
        undo.undo()
        #expect(editor.textView.string == "Before" && editor.attachments == files)
        editor.composer(editor.textView, didPasteAttachments: files, changeCount: 17)
        #expect(editor.attachments == files)
        undo.redo()
        #expect(editor.attachments == [files[1]])
        undo.undo()
        undo.undo()
        #expect(editor.textView.string == "Before" && editor.attachments.isEmpty)
        editor.composer(editor.textView, didPasteAttachments: files, changeCount: 17)
        #expect(editor.attachments == files)
    }

    @Test func aFileOnlySendRetiresTheFilesUndoAndRedoHistory() throws {
        let fixture = ComposerControllerFixture()
        let editor = fixture.controller
        let undo = try #require(editor.textView.undoManager)
        editor.textView.paste(.plain("Old caption"), changeCount: 1)
        editor.textView.setSelectedRange(NSRange(location: 0, length: 11))
        fixture.pressBackspace()
        editor.attach([.file(Self.file)])
        editor.removeAttachment(at: 0)
        undo.undo()
        #expect(undo.canRedo && undo.canUndo)
        fixture.pressReturn()
        #expect(fixture.host.sentAttachments == [[.file(Self.file)]])
        #expect(!undo.canUndo && !undo.canRedo)
    }

    /// Pasted, removed, pasted again from the same pasteboard content: the chip is back; pasted twice while it is there,
    /// it is there once.
    @Test func theSamePasteMakesItsChipAgainOnceTheChipWasRemoved() {
        let fixture = ComposerControllerFixture()
        let controller = fixture.controller

        controller.composer(controller.textView, didPasteAttachments: [.file(Self.file)], changeCount: 3)
        controller.composer(controller.textView, didPasteAttachments: [.file(Self.file)], changeCount: 3)
        let whileThere = controller.attachments
        controller.removeAttachment(at: 0)
        controller.composer(controller.textView, didPasteAttachments: [.file(Self.file)], changeCount: 3)

        #expect(whileThere == [.file(Self.file)])
        #expect(controller.attachments == [.file(Self.file)])
    }

    /// Pasted, sent, pasted again from the same pasteboard content: the chip is back for the next message.
    @Test func theSamePasteMakesItsChipAgainOnceTheChipWasSent() async {
        let fixture = ComposerControllerFixture()
        let controller = fixture.controller
        controller.composer(controller.textView, didPasteAttachments: [.file(Self.file)], changeCount: 3)

        fixture.pressReturn()
        await controller.sendsSettled()
        controller.composer(controller.textView, didPasteAttachments: [.file(Self.file)], changeCount: 3)

        #expect(fixture.host.sentAttachments == [[.file(Self.file)]])
        #expect(controller.attachments == [.file(Self.file)])
    }
}
