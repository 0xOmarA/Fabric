import FabricAPI
import FabricAppRole
import FabricCore
import FabricMedia
import FabricPresentation
import FabricSync
import FabricTestScratch
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// The conversation card's composer follows the card's own uploads through the production composition (DESIGN.md
/// 3.11.8, [C56]): the upload row reads every echo of the shown timeline, not only the rows the table shows. Weaker
/// oracle: the homeserver's answers are scripted as `UploadProgressCompositionTests` scripts them, the upload's `PUT`
/// held until the test answers it, and the permalink's `/context` answers the event alone.
///
/// No wait has a clock or a time limit: each waits at the scene's rest for the window's model, so a state that never
/// comes fails there.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct ComposerPaneCompositionTests {
    /// The event a permalink opens, which only the server holds.
    static let far = try! EventId("$far:fabric.test")

    /// The server's `/context` answer for `far`: the event alone, with tokens on both sides, so the window shows an
    /// island apart from the live end.
    static let farContext = #"""
        {"event":{"event_id":"$far:fabric.test","room_id":"!room0:fabric.test","type":"m.room.message","sender":"@alice:fabric.test",\#
        "origin_server_ts":1690000000000,"content":{"msgtype":"m.text","body":"far back"}},"events_before":[],"events_after":[],\#
        "start":"far-start","end":"far-end","state":[]}
        """#

    /// A file uploading from the conversation keeps the composer's upload row while the window shows a permalink's
    /// message far from the live end, where the table shows no echo: the row stays as it was, reads the board's
    /// 40 percent once the wire reports it, and goes once the server took the file. A row read from the table's rows
    /// would vanish as soon as the window left the live end.
    @Test func uploadRowStaysWhileTheWindowIsAwayFromTheLiveEnd() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1, messages: 3) { scene, _ in UploadProgressCompositionTests.scriptServer(scene.transport) }
        let room = open.rooms[0]
        open.scene.transport.answer(.get, "/_matrix/client/v3/rooms/\(room.rawValue)/context/\(Self.far.rawValue)", status: 200, body: Self.farContext)
        await open.waitUntilOwned()
        try await open.showRoomWithRows(room)
        let surface = open.window.pane.composerSurface
        _ = await open.session.mediaSends.send(.bytes(UploadProgressCompositionTests.file, name: "plan.pdf"), in: room, placement: .main, caption: .none)
        _ = await open.scene.transport.firstWrite(under: UploadProgressCompositionTests.uploadPrefix)
        await open.scene.settle { surface.uploads != nil }
        let atLiveEnd = surface.uploads

        // Act
        open.window.navigate(to: .event(open.account.key, room, Self.far, .main))
        await open.scene.settle { Self.showsIslandOfFar(open) }
        let away = surface.uploads
        let echoesShown = open.window.timeline.displayed.filter { item in
            if case .outgoing = item.content { true } else { false }
        }.count
        let fortyPercent = open.scene.transport.reportSent(percent: 40, of: .put, pathPrefix: UploadProgressCompositionTests.uploadPrefix)
        await open.scene.settle { (surface.uploads?.fraction ?? 0) > 0 }
        let atForty = surface.uploads
        open.scene.transport.answer(.put, pathPrefix: UploadProgressCompositionTests.uploadPrefix, status: 200, body: "{}")
        await open.scene.settle { surface.uploads == nil }
        let afterSent = surface.uploads
        await open.close()

        // Assert
        #expect(atLiveEnd?.percentage == "0%")
        #expect(away == atLiveEnd)
        #expect(echoesShown == 0)
        #expect(fortyPercent == [400])
        #expect(atForty?.percentage == "40%")
        #expect(afterSent == nil)
    }

    /// A file the conversation card's composer sends into a thread after Reply in Thread shows in the card's upload pill
    /// while it uploads, though its echo is no row of the main timeline, and the row goes once the server took the file.
    @Test func uploadRowShowsAFileSentIntoAThreadFromTheCard() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1, messages: 3) { scene, _ in UploadProgressCompositionTests.scriptServer(scene.transport) }
        let room = open.rooms[0]
        await open.waitUntilOwned()
        try await open.showRoomWithRows(room)
        let surface = open.window.pane.composerSurface
        let composer = try #require(open.window.pane.composer)
        let inThread = composer.beginThread(root: try EventId("$m0-0:fabric.test"), rooting: .mayRoot)
        composer.composer(composer.textView, didPasteAttachments: [.image(MediaCompositionTests.png, typeIdentifier: "public.png")], changeCount: 1)

        // Act
        composer.send()
        _ = await open.scene.transport.firstWrite(under: UploadProgressCompositionTests.uploadPrefix)
        await open.scene.settle { surface.uploads != nil }
        let uploading = surface.uploads
        let mainEchoes = open.window.timeline.model?.echoes.count
        open.scene.transport.answer(.put, pathPrefix: UploadProgressCompositionTests.uploadPrefix, status: 200, body: "{}")
        await open.scene.settle { surface.uploads == nil }
        let afterSent = surface.uploads
        await open.close()

        // Assert
        #expect(inThread)
        #expect(uploading != nil)
        #expect(mainEchoes == 0)
        #expect(afterSent == nil)
    }

    /// A file the thread card's own box sends into its thread never shows in the conversation's upload pill, while the
    /// thread's timeline counts it as its card's upload: the conversation's pill shows only what its own box sent (DESIGN.md
    /// 3.11.8, "sent from this card").
    @Test func uploadFromTheThreadCardNeverShowsInTheConversationsPill() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1, messages: 3) { scene, _ in UploadProgressCompositionTests.scriptServer(scene.transport) }
        let room = open.rooms[0]
        await open.waitUntilOwned()
        try await open.showRoomWithRows(room)
        open.window.openThread(try EventId("$m0-0:fabric.test"), in: open.timelineKey)
        let card = open.window.threadCard
        await open.scene.settle { card.composer != nil }
        let composer = try #require(card.composer)
        composer.composer(composer.textView, didPasteAttachments: [.image(MediaCompositionTests.png, typeIdentifier: "public.png")], changeCount: 1)

        // Act
        composer.send()
        _ = await open.scene.transport.firstWrite(under: UploadProgressCompositionTests.uploadPrefix)
        await open.scene.settle { card.timeline.model?.cardUploads.isEmpty == false }
        let threadUploads = card.timeline.model?.cardUploads.count
        let conversation = (pill: open.window.pane.composerSurface.uploads, uploads: open.window.timeline.model?.cardUploads.count)
        open.scene.transport.answer(.put, pathPrefix: UploadProgressCompositionTests.uploadPrefix, status: 200, body: "{}")
        await open.scene.settle { card.timeline.model?.cardUploads.isEmpty == true }
        await open.close()

        // Assert
        #expect(threadUploads == 1)
        #expect(conversation.pill == nil && conversation.uploads == 0)
    }

    /// A file the thread card's box sends is noted on the thread model the box came with, which the card's upload pill
    /// follows, even while the card's list shows no model at the moment of the send: the note never depends on what the
    /// card's list shows.
    @Test func threadCardSendIsNotedOnItsOwnThreadWhateverTheListShows() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1, messages: 3) { scene, _ in UploadProgressCompositionTests.scriptServer(scene.transport) }
        let room = open.rooms[0]
        await open.waitUntilOwned()
        try await open.showRoomWithRows(room)
        open.window.openThread(try EventId("$m0-0:fabric.test"), in: open.timelineKey)
        let card = open.window.threadCard
        await open.scene.settle { card.composer != nil }
        let composer = try #require(card.composer)
        let thread = try #require(card.composerTimeline)
        card.timeline.hide()
        composer.composer(composer.textView, didPasteAttachments: [.image(MediaCompositionTests.png, typeIdentifier: "public.png")], changeCount: 1)

        // Act
        composer.send()
        _ = await open.scene.transport.firstWrite(under: UploadProgressCompositionTests.uploadPrefix)
        let noted = (thread: thread.notedCardUploads, conversation: open.window.timeline.model?.notedCardUploads)
        let listShowedAModel = card.timeline.model != nil
        open.scene.transport.answer(.put, pathPrefix: UploadProgressCompositionTests.uploadPrefix, status: 200, body: "{}")
        await open.close()

        // Assert
        #expect(!listShowedAModel)
        #expect(noted.thread == 1)
        #expect(noted.conversation == 0)
    }

    /// A file the conversation's box sends into a thread with Reply in Thread while that thread is open in the thread card
    /// shows in the conversation's upload pill and never in the thread card's, though its echo is a row of the card's
    /// timeline: the thread card's pill shows only the files its own box sends (DESIGN.md 3.11.8, [C56]).
    @Test func uploadFromTheConversationIntoAnOpenThreadNeverShowsInTheThreadCardsPill() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1, messages: 3) { scene, _ in UploadProgressCompositionTests.scriptServer(scene.transport) }
        let room = open.rooms[0]
        await open.waitUntilOwned()
        try await open.showRoomWithRows(room)
        let root = try EventId("$m0-0:fabric.test")
        open.window.openThread(root, in: open.timelineKey)
        let card = open.window.threadCard
        await open.scene.settle { card.composer != nil && card.timeline.model != nil }
        let composer = try #require(open.window.pane.composer)
        let inThread = composer.beginThread(root: root, rooting: .mayRoot)
        composer.composer(composer.textView, didPasteAttachments: [.image(MediaCompositionTests.png, typeIdentifier: "public.png")], changeCount: 1)

        // Act
        composer.send()
        _ = await open.scene.transport.firstWrite(under: UploadProgressCompositionTests.uploadPrefix)
        await open.scene.settle { open.window.pane.composerSurface.uploads != nil && Self.showsAnUpload(card.timeline.model) }
        _ = await open.scene.rest()
        let uploading = (thread: card.composerSurface.uploads, threadUploads: card.timeline.model?.cardUploads.count, conversation: open.window.pane.composerSurface.uploads)
        open.scene.transport.answer(.put, pathPrefix: UploadProgressCompositionTests.uploadPrefix, status: 200, body: "{}")
        await open.scene.settle { open.window.pane.composerSurface.uploads == nil }
        await open.close()

        // Assert
        #expect(inThread)
        #expect(uploading.conversation != nil)
        #expect(uploading.threadUploads == 0)
        #expect(uploading.thread == nil)
    }

    /// Send as File on a message the conversation's box sent into a thread (Reply in Thread) that the server refused is
    /// chosen on its row in the thread card, the only place it shows: the file uploads in the thread card's pill, where
    /// the user acted, and never in the conversation's, and the pill goes once the upload is over. Every send into the
    /// room is refused, so the file's own message fails after its upload.
    @Test func sendAsFileOnAThreadMessageUploadsInTheThreadCardsPill() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1, messages: 3) { scene, _ in Self.scriptRefusingServer(scene.transport) }
        let room = open.rooms[0]
        await open.waitUntilOwned()
        try await open.showRoomWithRows(room)
        let root = try EventId("$m0-0:fabric.test")
        let composer = try #require(open.window.pane.composer)
        _ = composer.beginThread(root: root, rooting: .mayRoot)
        composer.textView.insertText("too long for a message", replacementRange: NSRange(location: NSNotFound, length: 0))
        composer.send()
        open.window.openThread(root, in: open.timelineKey)
        let card = open.window.threadCard
        var refused: TimelineItem?
        await open.scene.settle {
            refused = card.timeline.displayed.first {
                if case .outgoing(let echo) = $0.content, case .failed = echo.phase { true } else { false }
            }
            return refused != nil
        }
        let threadKey = try #require(card.timeline.model?.key)

        // Act
        open.window.pane.perform(.sendAsFile, on: try #require(refused), in: threadKey)
        _ = await open.scene.transport.firstWrite(under: UploadProgressCompositionTests.uploadPrefix)
        await open.scene.settle { card.composerSurface.uploads != nil }
        let uploading = (thread: card.composerSurface.uploads, conversation: open.window.pane.composerSurface.uploads)
        open.scene.transport.answer(.put, pathPrefix: UploadProgressCompositionTests.uploadPrefix, status: 200, body: "{}")
        await open.scene.settle { card.composerSurface.uploads == nil }
        await open.close()

        // Assert
        #expect(uploading.thread?.label.contains(MediaSends.pastedTextName) == true)
        #expect(uploading.conversation == nil)
    }

    /// A file the conversation's box sends that is never recorded (it cannot be read, so it is never staged) leaves no
    /// note of the card's uploads behind once the user was told: a note waits for its send's record, which never comes.
    @Test func fileThatIsNeverRecordedLeavesNoNoteOnTheCard() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1, messages: 3) { scene, _ in UploadProgressCompositionTests.scriptServer(scene.transport) }
        let room = open.rooms[0]
        await open.waitUntilOwned()
        try await open.showRoomWithRows(room)
        let composer = try #require(open.window.pane.composer)
        let missing = try TestScratch.newFolder(named: "never-written").appending(path: "missing.pdf", directoryHint: .notDirectory)
        composer.composer(composer.textView, didPasteAttachments: [.file(missing)], changeCount: 1)

        // Act
        composer.send()
        await open.scene.settle { !open.scene.prompts.informations.isEmpty }
        let notes = open.window.timeline.model?.notedCardUploads
        await open.close()

        // Assert
        #expect(open.scene.prompts.informations.count == 1)
        #expect(notes == 0)
    }

    /// Send as File on a refused message whose file the preparer refuses (the server states a 4-byte upload limit, the
    /// text is longer) leaves no note of the card's uploads behind once the user was told why: the file is never recorded,
    /// so no record would ever end its note. The message stays where it was.
    @Test func sendAsFileWhoseFileIsNeverPreparedLeavesNoNoteOnTheCard() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1, messages: 3) { scene, _ in
            Self.scriptRefusingServer(scene.transport)
            scene.transport.answer(.get, UploadProgressCompositionTests.configPath, status: 200, body: #"{"m.upload.size":4}"#)
        }
        let room = open.rooms[0]
        await open.waitUntilOwned()
        _ = await UploadLimitCompositionTests.recordedLimit(of: open.session.surface, in: open.scene)
        try await open.showRoomWithRows(room)
        let composer = try #require(open.window.pane.composer)
        composer.textView.insertText("too long for a message", replacementRange: NSRange(location: NSNotFound, length: 0))
        composer.send()
        var refused: TimelineItem?
        await open.scene.settle {
            refused = open.window.timeline.displayed.first {
                if case .outgoing(let echo) = $0.content, case .failed = echo.phase { true } else { false }
            }
            return refused != nil
        }
        let model = try #require(open.window.timeline.model)

        let refusal = AppCopy.fileNotSent(.tooLarge(limit: 4))

        // Act
        open.window.pane.perform(.sendAsFile, on: try #require(refused), in: model.key)
        await open.scene.settle { open.scene.prompts.informations.contains(refusal) }
        let notes = model.notedCardUploads
        let told = open.scene.prompts.informations.filter { $0 == refusal }.count
        await open.close()

        // Assert
        #expect(told == 1)
        #expect(notes == 0)
    }

    /// The server `scriptServer` scripts, refusing every send into the room as forbidden.
    static func scriptRefusingServer(_ transport: CountingTransport) {
        transport.answer(.get, UploadProgressCompositionTests.configPath, status: 404, body: #"{"errcode":"M_UNRECOGNIZED","error":"no"}"#)
        transport.answer(.post, UploadProgressCompositionTests.createPath, status: 200, body: #"{"content_uri":"mxc://fabric.test/plan"}"#)
        transport.answer(.put, pathPrefix: "/_matrix/client/v3/rooms/!room0:fabric.test/send/", status: 403, body: #"{"errcode":"M_FORBIDDEN","error":"No"}"#)
    }

    /// Whether `model` holds an echo that is uploading now.
    static func showsAnUpload(_ model: TimelineModel?) -> Bool {
        model?.echoes.contains {
            if case .outgoing(let echo) = $0.content, case .uploading = echo.phase { true } else { false }
        } == true
    }

    /// Whether the window's timeline shows `far` placed, in a window that does not reach the live end.
    static func showsIslandOfFar(_ open: OpenWindow) -> Bool {
        guard let model = open.window.timeline.model, model.focus == .placed(far), case .loaded(let loaded) = model.content else {
            return false
        }
        return loaded.output.liveEdge == .notAtLiveEnd && open.window.timeline.displayed.contains { $0.id == .item(.event(far)) }
    }
}
