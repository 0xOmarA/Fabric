import AppKit
import FabricAPI
import FabricAppRole
import FabricCore
import FabricPresentation
import FabricRichText
import FabricStrings
import FabricTestScratchTesting
import FabricTestTime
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

    /// A link dropped on the production window where no view inside takes the drag reaches the window's link entry as
    /// the text the activation queue opens, as Open Link… does; text that is no link is not taken, and nothing is taken
    /// while a sheet is up on the window. Fails if the window's root takes no drags, or opens a link that is no link or
    /// one dropped behind a sheet.
    @Test func aLinkDroppedOnTheWindowReachesTheEntryMatrixUrisUse() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        var handed: [String] = []
        open.window.openLink = { text in handed.append(text) }
        let link = try #require(PastedLink(Self.message))
        let field = open.window.shell.field
        let drops = { (text: String) -> Bool in
            let drag = TextDrag(text)
            defer { drag.release() }
            return !field.draggingEntered(drag).isEmpty && field.performDragOperation(drag)
        }

        // Act
        let tookLink = drops(Self.message)
        let tookWords = drops("hello")
        await open.commandsSettled()
        let beforeSheet = handed
        let shellWindow = try #require(open.window.window as? ShellWindow)
        let holdsSheet = shellWindow.holdsSheet
        shellWindow.holdsSheet = { true }
        let underSheet = drops(Self.message)
        shellWindow.holdsSheet = holdsSheet
        await open.commandsSettled()
        await open.close()

        // Assert
        #expect(tookLink)
        #expect(!tookWords)
        #expect(beforeSheet == [link.link.matrixURI].compactMap { $0 })
        #expect(!underSheet)
        #expect(handed == beforeSheet)
    }
}

extension OpenLinkCompositionTests {
    /// A link handed over by the Service while the main window is closed brings the window back through its
    /// presentation (placed before it shows) and lands on what it names; text that is no link brings it back to say so.
    /// Fails if the link opens nothing, opens behind a closed window, or the text that is no link passes without a word.
    @Test func aLinkHandedOverWithTheWindowClosedReopensItAndLands() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        guard case .offscreen(let surfaces) = open.scene.parts.presentation else {
            Issue.record("the scene presents on screen")
            await open.close()
            return
        }
        open.window.window?.orderOut(nil)
        let shownBefore = surfaces.events.filter { $0 == .shown(.mainWindow) }.count

        // Act
        await open.composition.queue.open(linkText: "matrix:u/alice:fabric.test")
        await open.scene.settle { open.window.inspector.content == .profile(AppScene.alice) }
        let shownForLink = surfaces.events.filter { $0 == .shown(.mainWindow) }.count - shownBefore
        let profile = open.window.inspector.content
        open.window.window?.orderOut(nil)
        await open.composition.queue.open(linkText: "hello")
        await open.scene.settle { !open.scene.prompts.informations.isEmpty }
        let shownForWords = surfaces.events.filter { $0 == .shown(.mainWindow) }.count - shownBefore - shownForLink
        let said = open.scene.prompts.informations
        await open.close()

        // Assert
        #expect(shownForLink >= 1)
        #expect(profile == .profile(AppScene.alice))
        #expect(shownForWords >= 1)
        #expect(said == [AppCopy.linkRefused(.unreadable)])
    }
}

extension OpenLinkCompositionTests {
    /// Nothing anyone else could see leaves the Mac because a link was handed over (the Service, a drop on the Dock icon)
    /// or dropped on the window (the owner's rule; asking first, the lead's decision of 2026-11-19): a link to a
    /// conversation on another server asks first, naming the server, and sends nothing until answered; answered No,
    /// nothing was asked of anyone; answered Look Up, its preview shows and nothing is joined; a link dropped on the
    /// window asks the same question without saying it came from outside Fabric; a link to a person shows the profile and
    /// opens no conversation; a link to a message of a conversation the account is in goes there and asks nothing. No
    /// write request of any kind (join, invitation, receipt, read marker, message, state, typing) starts and no intent is
    /// queued between the first link and the last, once the account's own start-up work (its device keys and identity)
    /// has ended. Fails if a link sends or looks anything up before the answer, or asks about a conversation it holds.
    @Test func aLinkHandedOverOrDroppedSendsNothingAnyoneSees() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1) { scene, account in
            scene.transport.answer(
                .get, "/_matrix/client/v1/room_summary/!elsewhere:a.example", status: 200,
                body: #"{"room_id":"!elsewhere:a.example","name":"Elsewhere","num_joined_members":4,"world_readable":false,"guest_can_join":false,"join_rule":"public"}"#)
            try await scene.recordFacts(versions: ["v1.15"], of: account.key)
        }
        await open.waitUntilOwned()
        await open.commandsSettled()
        for kind in ["e2ee.uploadKeys", "e2ee.confirmIdentity"] {
            _ = try await open.scene.waitForIntentStates(kind, of: open.account.key, feed: open.session.surface.feed) { $0.isEmpty }
        }
        let writes = { () -> Int in
            [HTTPMethod.post, .put, .delete].reduce(0) { $0 + open.scene.transport.requests($1, under: "/_matrix").count }
        }
        let lookedUp = { (server: String) -> Int in
            open.scene.transport.paths.count { ($0.removingPercentEncoding ?? $0).contains(server) }
        }
        let writesBefore = writes()
        let intentsBefore = try await open.scene.intentKinds(of: open.account.key)
        let carol = try UserId("@carol:fabric.test")
        let field = open.window.shell.field
        let person = TextDrag("https://matrix.to/#/@carol:fabric.test")
        let conversation = TextDrag("https://matrix.to/#/!far:c.example?via=c.example")
        defer {
            person.release()
            conversation.release()
        }
        let elsewhere = "This link points to a conversation on b.example that you are not in. Look it up?"
        let far = "This link points to a conversation on c.example that you are not in. Look it up?"
        open.scene.prompts.answers[elsewhere] = .cancelled
        open.scene.prompts.answers[far] = .cancelled

        // Act
        await open.composition.queue.open(linkText: "https://matrix.to/#/!elsewhere:a.example?via=b.example")
        await open.scene.settle { open.window.statistics.linkLookUpsCancelled == 1 }
        _ = await open.scene.rest()
        let lookedUpAfterNo = lookedUp("elsewhere")
        let previewAfterNo = RoomLinksCompositionTests.preview(in: open)
        open.scene.prompts.answers[elsewhere] = .confirmed
        await open.composition.queue.open(linkText: "https://matrix.to/#/!elsewhere:a.example?via=b.example")
        await open.scene.settle { RoomLinksCompositionTests.preview(in: open)?.actionButton.isHidden == false }
        let previewShown = RoomLinksCompositionTests.preview(in: open)?.shownLines.first
        let droppedConversation = !field.draggingEntered(conversation).isEmpty && field.performDragOperation(conversation)
        await open.scene.settle { open.window.statistics.linkLookUpsCancelled == 2 }
        let droppedPerson = !field.draggingEntered(person).isEmpty && field.performDragOperation(person)
        await open.scene.settle { open.window.inspector.content == .profile(carol) }
        let profile = open.window.inspector.content
        let askedBeforeHeld = open.scene.prompts.confirmations.count
        await open.composition.queue.open(linkText: "https://matrix.to/#/\(open.rooms[0].rawValue)/$launch:fabric.test")
        await open.scene.settle { open.session.shownRoom == open.rooms[0] || !open.scene.prompts.informations.isEmpty }
        await open.scene.time.advance(by: Self.paneCurtainBound)
        await open.scene.settle { !open.window.paneCurtainShows }
        await open.commandsSettled()
        let writesAfter = writes()
        let intentsAfter = try await open.scene.intentKinds(of: open.account.key)
        let asked = open.scene.prompts.confirmations
        let lookedUpFar = lookedUp("c.example")
        await open.close()

        // Assert
        #expect(lookedUpAfterNo == 0, "answered No, nothing was asked of anyone")
        #expect(previewAfterNo == nil)
        #expect(previewShown == "Elsewhere")
        #expect(droppedConversation && droppedPerson)
        #expect(lookedUpFar == 0)
        #expect(profile == .profile(carol))
        #expect(asked.map(\.message) == [elsewhere, elsewhere, far])
        #expect(asked.first?.detail.contains("This link was opened from outside Fabric") == true)
        #expect(asked.last?.detail.contains("opened from outside Fabric") == false, "a drop on the window is the window's own")
        #expect(asked.count == askedBeforeHeld, "a link to a message of a conversation the account holds asks nothing")
        #expect(writesAfter == writesBefore)
        #expect(Set(intentsAfter).subtracting(intentsBefore).isEmpty)
    }
}

extension OpenLinkCompositionTests {
    /// Past the bound of the picture the window lays over the conversation pane while it switches conversations
    /// (`MainWindowController.paneCurtainBound`, 500 ms): a linked message the conversation cannot show yet (its read is
    /// never answered here) draws no first rows, so the picture lifts at its bound, on the scene's clock, and the
    /// window's commands settle only then.
    static let paneCurtainBound = Duration.milliseconds(600)
}

/// A drag carrying text alone, on a pasteboard of its own (never the general pasteboard), with no drag session.
@MainActor
private final class TextDrag: NSObject, NSDraggingInfo {
    /// The drag's pasteboard, unique to it.
    let draggingPasteboard = NSPasteboard.withUniqueName()
    /// The drag's sequence number.
    let draggingSequenceNumber: Int
    /// The next drag's number.
    private static var sequence = 5_000

    /// A drag carrying `text`.
    init(_ text: String) {
        Self.sequence += 1
        draggingSequenceNumber = Self.sequence
        super.init()
        draggingPasteboard.declareTypes([.string], owner: nil)
        draggingPasteboard.setString(text, forType: .string)
    }

    /// Drops the pasteboard's contents.
    func release() {
        draggingPasteboard.releaseGlobally()
    }

    /// No window.
    var draggingDestinationWindow: NSWindow? { nil }
    /// Copy.
    var draggingSourceOperationMask: NSDragOperation { [.copy, .generic] }
    /// The origin.
    var draggingLocation: NSPoint { .zero }
    /// The origin.
    var draggedImageLocation: NSPoint { .zero }
    /// No image.
    var draggedImage: NSImage? { nil }
    /// Another application's drag.
    var draggingSource: Any? { nil }
    /// The default formation.
    var draggingFormation: NSDraggingFormation {
        get { .default }
        set {}
    }
    /// No animation.
    var animatesToDestination: Bool {
        get { false }
        set {}
    }
    /// One item.
    var numberOfValidItemsForDrop: Int {
        get { 1 }
        set {}
    }
    /// No spring loading.
    var springLoadingHighlight: NSSpringLoadingHighlight { .none }

    /// Nothing slides.
    func slideDraggedImage(to screenPoint: NSPoint) {}
    /// No items are enumerated.
    func enumerateDraggingItems(
        options enumOpts: NSDraggingItemEnumerationOptions, for view: NSView?, classes classArray: [AnyClass],
        searchOptions: [NSPasteboard.ReadingOptionKey: Any], using block: (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void
    ) {}
    /// Nothing to reset.
    func resetSpringLoading() {}
}
