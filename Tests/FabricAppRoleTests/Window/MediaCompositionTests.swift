import AppKit
import FabricAPI
import FabricAccount
import FabricAppRole
import FabricCore
import FabricMedia
import FabricPresentation
import FabricTestScratch
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// The account's media composed into the window (ES 1.5, 1.8.1, 1.8.5): the timeline's image rows ask the shown
/// account's media repository, a media row and the room's gallery open through it, and the composer's files are staged
/// as ciphertext and sent as media messages (read back from the store as the owner's intents and from the staging
/// folder).
@MainActor
@Suite(.serialized, .scratchDirectory)
struct MediaCompositionTests {
    /// The image rows of the shown room register their interest with the account's media repository, which asks the
    /// homeserver for the thumbnail.
    @Test func imageRowsOfTheShownRoomAskTheAccountsRepository() async throws {
        let open = try await OpenWindow.launch(rooms: 1, extra: [Self.image("$beach:fabric.test", media: "beach")])

        try await open.showRoomWithRows(open.rooms[0])
        await open.scene.settle { open.window.mediaInterest.statistics.subscribed > 0 }
        await open.scene.transport.waitForRequests(1)
        await open.scene.settle { open.scene.transport.paths.contains { $0.contains("/media/thumbnail/fabric.test/beach") } }
        let paths = open.scene.transport.paths
        await open.close()

        #expect(open.window.mediaInterest.statistics.subscribed >= 1)
        #expect(paths.contains { $0.contains("/media/thumbnail/fabric.test/beach") })
    }

    /// A room with an avatar asks the account's repository for its crop thumbnail from the room list's standard rows (ES
    /// 1.8.4; compact rows keep a room's glyph, DESIGN.md 3.4.4).
    @Test func roomListAsksTheRepositoryForARoomsAvatar() async throws {
        let scene = try AppScene()
        let account = try await scene.signIn()
        try await scene.join([SceneRoom(room: try RoomId("!pictured:fabric.test"), name: "Pictured", avatar: "room-face")], in: account.key)
        let composition = scene.composition()

        let run = scene.launch(composition)
        await scene.runUntilFirstFrame()
        await scene.milestones.waitFor("runtimeStarted")
        let avatars = try #require(composition.window?.session?.avatars)
        composition.window?.session?.list.setDensity(.standard)
        await scene.settle { avatars.statistics.subscribed > 0 && scene.transport.paths.contains { $0.contains("/media/thumbnail/fabric.test/room-face") } }
        let paths = scene.transport.paths
        _ = await scene.quit(composition, run: run)

        #expect(avatars.statistics.subscribed == 1)
        #expect(paths.contains { $0.contains("/media/thumbnail/fabric.test/room-face") })
    }

    /// An opened picture fetches its original through the repository; a download that fails says why in the media viewer
    /// (DESIGN.md C71) instead of doing nothing, and raises no alert of its own.
    @Test func openingAMediaRowFetchesTheOriginalAndExplainsAFailure() async throws {
        let open = try await OpenWindow.launch(rooms: 1, extra: [Self.image("$beach:fabric.test", media: "beach")])
        open.scene.transport.answer(
            .get, "/_matrix/client/v1/media/download/fabric.test/beach", status: 404, body: #"{"errcode":"M_NOT_FOUND","error":"Not found"}"#)
        try await open.showRoomWithRows(open.rooms[0])
        let row = try #require(open.window.timeline.displayed.first { if case .media = $0.content { true } else { false } })

        open.window.pane.openRow(row, in: open.timelineKey)
        await open.scene.settle { open.window.statistics.mediaOpenFailures + open.window.statistics.mediaFilesOpened == 1 }
        let paths = open.scene.transport.paths
        let viewer = MediaViewer.showing(in: open.window.window)
        await open.scene.settle { if case .failed = viewer?.view.phase { true } else { false } }
        let phase = viewer?.view.phase
        viewer?.close()
        await open.close()

        #expect(open.window.statistics.mediaOpens == 1)
        #expect(paths.contains { $0.contains("/media/download/fabric.test/beach") })
        #expect(open.window.statistics.mediaOpenFailures == 1)
        if case .failed(let reason, _) = phase {
            #expect(!reason.isEmpty)
        } else {
            Issue.record("the viewer does not say the original failed: \(String(describing: phase))")
        }
        #expect(open.scene.prompts.informations.isEmpty)
        #expect(open.scene.prompts.retryOffers.isEmpty)
    }

    /// A document whose download failed is said with Try Again (a picture says it in the media viewer
    /// instead); Try Again asks the server again and opens the file in Quick Look, and one failure was said.
    @Test func tryAgainAfterAFailedDocumentAsksTheServerAgainAndOpens() async throws {
        let open = try await OpenWindow.launch(rooms: 1, extra: [Self.document("$late:fabric.test", media: "late")])
        let path = "/_matrix/client/v1/media/download/fabric.test/late"
        let refused = #"{"errcode":"M_FORBIDDEN","error":"Refused"}"#
        open.scene.transport.answerOnce(.get, path, status: 403, body: refused)
        open.scene.transport.answer(.get, pathPrefix: path, status: 200, bytes: Array(Self.png))
        try await open.showRoomWithRows(open.rooms[0])
        let row = try #require(open.window.timeline.displayed.first { if case .media = $0.content { true } else { false } })

        open.window.pane.openRow(row, in: open.timelineKey)
        await open.scene.settle { open.window.statistics.mediaOpenFailures == 1 }
        let preview = try #require(open.session.viewing.quickLookShown.first)
        let state = try #require(preview.pane.subviews.compactMap { $0 as? TextStateView }.first)
        let retry = try #require(state.buttons.first)
        retry.performClick(nil)
        await open.scene.settle { open.window.statistics.mediaFilesOpened == 1 }
        let asked = open.scene.transport.paths.filter { $0.contains("/media/download/fabric.test/late") }.count
        #expect(open.session.viewing.quickLookShown.first === preview && preview.shownURL != nil)
        #expect(open.scene.prompts.retryOffers.isEmpty)
        await open.close()

        #expect(asked == 2)
        #expect(open.window.statistics.mediaOpenFailures == 1)
        #expect(open.window.statistics.mediaRetries == 1)
    }

    /// A document the server says is gone (404 `M_NOT_FOUND`) is said as gone, once, with no Try Again, which could
    /// never succeed (N28L-7). Mistake: a gone file offered Try Again with the connection sentence.
    @Test func aGoneDocumentIsSaidWithoutTryAgain() async throws {
        let open = try await OpenWindow.launch(rooms: 1, extra: [Self.document("$gone:fabric.test", media: "gone")])
        let path = "/_matrix/client/v1/media/download/fabric.test/gone"
        open.scene.transport.answer(.get, pathPrefix: path, status: 404, body: #"{"errcode":"M_NOT_FOUND","error":"Not found"}"#)
        try await open.showRoomWithRows(open.rooms[0])
        let row = try #require(open.window.timeline.displayed.first { if case .media = $0.content { true } else { false } })
        let connection = MediaOpenFailure.unavailable(.network(.serverUnavailable(status: 503))).explanation

        open.window.pane.openRow(row, in: open.timelineKey)
        await open.scene.settle { open.window.statistics.mediaOpenFailures == 1 }
        let asked = open.scene.transport.paths.filter { $0.contains("/media/download/fabric.test/gone") }.count
        let preview = try #require(open.session.viewing.quickLookShown.first)
        let state = try #require(preview.pane.subviews.compactMap { $0 as? TextStateView }.first)
        let message = try #require(state.bodyLabel?.stringValue)
        #expect(preview.shownURL == nil && state.buttons.isEmpty)
        #expect(open.scene.prompts.informations.isEmpty && open.scene.prompts.retryOffers.isEmpty)
        await open.close()

        #expect(asked == 1 && !message.isEmpty && message != connection)
        #expect(open.window.statistics.mediaRetries == 0)
    }

    /// A file pasted into the composer is sent with Return: it is staged as ciphertext (never its plaintext) and its
    /// media message is queued as a send.
    @Test func pastedFileIsStagedAsCiphertextAndSentWithReturn() async throws {
        let open = try await OpenWindow.launch(rooms: 1, messages: 1)
        try await open.showRoomWithRows(open.rooms[0])
        let picture = try TestScratch.newFolder(named: "picture").appending(path: "dot.png")
        try Self.png.write(to: picture)
        let composer = try #require(open.window.pane.composer)
        composer.composer(composer.textView, didPasteAttachments: [.file(picture)], changeCount: 1)

        composer.send()
        let kinds = try await open.intentKinds(holding: "sync.sendRoomEvent", orOnceEnded: { await open.commandsSettled() })
        await open.commandsSettled()
        let staged = try Self.stagedFiles(of: open)
        await open.close()

        #expect(kinds.contains("sync.sendRoomEvent"))
        #expect(open.window.statistics.filesSent == 1)
        #expect(composer.attachments.isEmpty)
        #expect(staged.isEmpty == false)
        #expect(staged.allSatisfy { $0 != Self.png })
    }

    /// Long pasted text the user chose to send as a file is sent as a text file.
    @Test func longTextChosenAsAFileIsSentAsATextFile() async throws {
        let open = try await OpenWindow.launch(rooms: 1, messages: 1)
        try await open.showRoomWithRows(open.rooms[0])
        let composer = try #require(open.window.pane.composer)

        open.window.pane.composer(composer, sendAsFile: String(repeating: "a long line of text\n", count: 4_000))
        let kinds = try await open.intentKinds(holding: "sync.sendRoomEvent", orOnceEnded: { await open.commandsSettled() })
        await open.commandsSettled()
        await open.close()

        #expect(kinds.contains("sync.sendRoomEvent"))
        #expect(open.window.statistics.filesSent == 1)
    }

    /// The bytes of every file in the account's staging folder.
    static func stagedFiles(of open: OpenWindow) throws -> [Data] {
        let staging = open.scene.paths.account(open.account.key).staging
        let names = try FileManager.default.contentsOfDirectory(atPath: staging.path(percentEncoded: false))
        return try names.filter { !$0.hasPrefix(".") && $0 != "spill" }.map { try Data(contentsOf: staging.appending(path: $0)) }
    }

    /// An image message of the shown room naming `media` on the homeserver.
    static func image(_ id: String, media: String) -> SceneMessage {
        SceneMessage(
            room: try! RoomId("!room0:fabric.test"), id: id, type: "m.room.message",
            content: #"{"msgtype":"m.image","body":"\#(media).png","url":"mxc://fabric.test/\#(media)","info":{"mimetype":"image/png","w":400,"h":300,"size":1234}}"#,
            timestamp: 1_700_000_100_000)
    }

    /// Alice's PDF document `media`.pdf in the first room.
    static func document(_ id: String, media: String) -> SceneMessage {
        SceneMessage(
            room: try! RoomId("!room0:fabric.test"), id: id, type: "m.room.message",
            content: #"{"msgtype":"m.file","body":"\#(media).pdf","url":"mxc://fabric.test/\#(media)","info":{"mimetype":"application/pdf","size":1234}}"#,
            timestamp: 1_700_000_100_000)
    }

    /// A 1 × 1 PNG.
    static let png = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==")!
}
