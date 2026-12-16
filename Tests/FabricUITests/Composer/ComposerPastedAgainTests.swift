import AppKit
import FabricUI
import Foundation
import Testing

/// Pasting the same files again (L4): a pasteboard's content makes its chip once while the chip is there, and again once
/// the chip was removed or sent, where before a second paste of the same content did nothing and said nothing.
@MainActor
struct ComposerPastedAgainTests {
    /// The pasted file.
    static let file = URL(filePath: "/Users/someone/Pictures/beach.jpg")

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
