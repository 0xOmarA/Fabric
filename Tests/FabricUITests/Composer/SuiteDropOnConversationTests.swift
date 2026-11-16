import AppKit
import FabricPlatform
import FabricTestScratch
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// The in-app driver's drop step against the conversation's own drop target: a drop at a point of the transcript
/// reaches the card (`ConversationDropView`), which reads the files from the step's stand-in pasteboard exactly as
/// from a drag out of Finder and makes them chips; row C5's drop is therefore the app's real drop path, and a row that
/// sees no chip after it cannot be told "nothing happened" by the step itself.
@MainActor
@Suite(.scratchDirectory)
struct SuiteDropOnConversationTests {
    /// The card in a window that is never shown, at the window's content.
    static func window(_ card: ConversationDropView) -> NSWindow {
        let window = NSWindow(contentRect: card.frame, styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        let content = NSView(frame: card.frame)
        content.addSubview(card)
        window.contentView = content
        return window
    }

    /// A drop of two files at the transcript's middle reaches the card and becomes its two chips, in order.
    @Test func dropStepOnTheTranscriptMakesChips() throws {
        // Arrange
        let fixture = ComposerControllerFixture()
        let (card, _) = ConversationDropTests.card(fixture)
        let window = Self.window(card)
        let files = [try ConversationDropTests.file("a.txt"), try ConversationDropTests.file("b.txt")]

        // Act
        let line = SuiteDrop.drop(files: files, at: NSPoint(x: 450, y: 500), in: window, sequence: 41)

        // Assert
        #expect(line["destination"] as? String == "ConversationDropView")
        #expect(line["performed"] as? Bool == true)
        #expect(fixture.controller.attachments == files.map(ComposerAttachment.file))
    }

    /// The stand-in pasteboard reads as a drag of files from Finder to the composer's own reading of drops.
    @Test func standInPasteboardReadsAsDroppedFiles() throws {
        // Arrange
        let files = [try ConversationDropTests.file("c.txt")]

        // Act
        let read = ComposerPasteboard.dropped(on: SuiteDropPasteboard(files: files))

        // Assert
        #expect(read == files.map(ComposerAttachment.file))
    }
}
