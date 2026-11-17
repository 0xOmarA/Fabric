import AppKit
import FabricAppRole
import FabricCore
import FabricPresentation
import FabricRichText
import FabricStrings
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// The ways into Fabric for a link to a message from inside the window (the owner's request of 2026-11-17): File ›
/// Open Link… asks for a link and reads it at once, and the search field's "Go to message" row; both hand the link's
/// text to the entry a `matrix:` URI opened from another app goes to (the activation queue's `open(urls:)`), so it
/// lands the same way. Made-up IDs on example.org.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct OpenLinkCompositionTests {
    /// A link to the message `$launch` of `!plans:example.org`.
    static let message = "https://matrix.to/#/!plans:example.org/$launch?via=example.org"

    /// Open Link…'s sheet says what a pasted text is as it is pasted, and offers Open only for a link. Fails if Open is
    /// offered for text that is not a link, if a link to a message reads as anything else, or if the line stays.
    @Test func theSheetReadsAPastedLinkAtOnceAndOffersOpenOnlyForALink() throws {
        // Arrange
        let (sheet, field) = SheetPrompts.linkSheet()
        let confirm = try #require(sheet.confirmButton)
        var seen: [(String?, Bool)] = []
        let type = { (text: String) in
            field.text = text
            field.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification))
            seen.append((sheet.detailLabel?.stringValue, confirm.isEnabled))
        }
        let before = (sheet.detailLabel?.stringValue, confirm.isEnabled)

        // Act
        type("hello")
        type(Self.message)
        type("https://matrix.to/#/!plans:example.org?via=example.org")
        type("https://matrix.to/#/@alice:example.org")
        type("")

        // Assert
        #expect(before.0 == L10n.openLinkDetail() && before.1 == false)
        #expect(seen.map(\.0) == [
            L10n.openLinkUnreadable(), L10n.openLinkReadsMessage(), L10n.openLinkReadsConversation(), L10n.openLinkReadsPerson(), L10n.openLinkDetail(),
        ])
        #expect(seen.map(\.1) == [false, true, true, true, false])
    }

    /// A megabyte pasted into Open Link…'s sheet is refused with the sentence malformed text gets, and Open is not
    /// offered, even when the text begins as a link the link parser would read. Fails if the sheet reads it as a link.
    @Test func theSheetRefusesAMegabyteOfTextAsItRefusesMalformedText() throws {
        // Arrange
        let (sheet, field) = SheetPrompts.linkSheet()
        let confirm = try #require(sheet.confirmButton)
        let huge = Self.message + "&pad=" + String(repeating: "a", count: 1 << 20)
        #expect(MatrixLink.parse(huge) != nil)

        // Act
        field.text = huge
        field.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification))

        // Assert
        #expect(sheet.detailLabel?.stringValue == L10n.openLinkUnreadable())
        #expect(!confirm.isEnabled)
        #expect(SheetPrompts.reading(of: huge).link == nil)
    }

    /// File › Open Link… ⌘O is offered with an account shown; a link opened in its sheet, and the search field's "Go to
    /// message", reach the window's link entry as the text the activation queue opens; a cancelled sheet hands nothing.
    @Test func openLinkAndTheSearchRowHandTheLinkToTheEntryMatrixUrisUse() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        var handed: [String] = []
        open.window.openLink = { text in handed.append(text) }
        let link = try #require(PastedLink(Self.message))
        let offered = open.window.canPerform(.openLink)

        // Act
        open.window.perform(.openLink)
        await open.commandsSettled()
        let afterCancel = handed
        open.scene.prompts.linkToOpen = .open(link)
        open.window.perform(.openLink)
        await open.commandsSettled()
        open.window.searchField.onOpenLink(link.link)
        await open.commandsSettled()
        let sheets = open.scene.prompts.linkSheets
        await open.close()

        // Assert
        #expect(offered)
        #expect(afterCancel.isEmpty)
        #expect(sheets == 2)
        #expect(handed == [link.link.matrixURI, link.link.matrixURI].compactMap { $0 })
        #expect(handed.first.flatMap(MatrixLink.parse) == link.link)
    }
}
