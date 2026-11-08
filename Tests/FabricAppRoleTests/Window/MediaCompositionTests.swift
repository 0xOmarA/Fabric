import AppKit
import FabricAPI
import FabricAccount
import FabricAppRole
import FabricCore
import FabricMedia
import FabricPresentation
import FabricStore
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
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1, extra: [Self.image("$beach:fabric.test", media: "beach")])

        // Act
        try await open.showRoomWithRows(open.rooms[0])
        await open.scene.settle { open.window.mediaInterest.statistics.subscribed > 0 }
        await open.scene.transport.waitForRequests(1)
        await open.scene.settle { open.scene.transport.paths.contains { $0.contains("/media/thumbnail/fabric.test/beach") } }
        let paths = open.scene.transport.paths
        await open.close()

        // Assert
        #expect(open.window.mediaInterest.statistics.subscribed >= 1)
        #expect(paths.contains { $0.contains("/media/thumbnail/fabric.test/beach") })
    }

    /// A room with an avatar asks the account's repository for its crop thumbnail from the room list's standard rows (ES
    /// 1.8.4; compact rows keep a room's glyph, DESIGN.md 3.4.4).
    @Test func roomListAsksTheRepositoryForARoomsAvatar() async throws {
        // Arrange
        let scene = try AppScene()
        let account = try await scene.signIn()
        try await scene.join([SceneRoom(room: try RoomId("!pictured:fabric.test"), name: "Pictured", avatar: "room-face")], in: account.key)
        let composition = scene.composition()

        // Act
        let run = scene.launch(composition)
        await scene.runUntilFirstFrame()
        await scene.milestones.waitFor("runtimeStarted")
        let avatars = try #require(composition.window?.session?.avatars)
        composition.window?.session?.list.setDensity(.standard)
        await scene.settle { avatars.statistics.subscribed > 0 && scene.transport.paths.contains { $0.contains("/media/thumbnail/fabric.test/room-face") } }
        let paths = scene.transport.paths
        _ = await scene.quit(composition, run: run)

        // Assert
        #expect(avatars.statistics.subscribed == 1)
        #expect(paths.contains { $0.contains("/media/thumbnail/fabric.test/room-face") })
    }

    /// A double-clicked media row fetches its original through the repository; a download that fails tells the user why
    /// instead of doing nothing.
    @Test func openingAMediaRowFetchesTheOriginalAndExplainsAFailure() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1, extra: [Self.image("$beach:fabric.test", media: "beach")])
        open.scene.transport.answer(
            .get, "/_matrix/client/v1/media/download/fabric.test/beach", status: 404, body: #"{"errcode":"M_NOT_FOUND","error":"Not found"}"#)
        try await open.showRoomWithRows(open.rooms[0])
        let row = try #require(open.window.timeline.displayed.first { if case .media = $0.content { true } else { false } })

        // Act
        open.window.pane.openRow(row, in: open.timelineKey)
        await open.scene.settle { open.window.statistics.mediaOpenFailures + open.window.statistics.mediaFilesOpened == 1 }
        let paths = open.scene.transport.paths
        await open.close()

        // Assert
        #expect(open.window.statistics.mediaOpens == 1)
        #expect(paths.contains { $0.contains("/media/download/fabric.test/beach") })
        #expect(open.scene.prompts.informations.count == open.window.statistics.mediaOpenFailures)
    }

    /// Room Info's Media and Files opens the room's gallery, which lists the room's image.
    @Test func roomInfoOpensTheGalleryOfTheRoomsFiles() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1, extra: [Self.image("$beach:fabric.test", media: "beach")])
        open.session.open(open.rooms[0], origin: .keyboard)
        open.window.perform(.roomInfo)
        await open.commandsSettled()
        let info = try #require(open.window.inspector.shown as? RoomInfoController)

        // Act
        info.showGallery(nil)
        let gallery = open.session.galleries[open.rooms[0]]?.galleryViewController
        await open.scene.settle { gallery?.shownEntries.isEmpty == false }
        let entries = gallery?.shownEntries.map(\.id) ?? []
        await open.close()

        // Assert
        #expect(open.window.statistics.galleriesShown == 1)
        #expect(entries == [try EventId("$beach:fabric.test")])
    }

    /// A file pasted into the composer is sent with Return: it is staged as ciphertext (never its plaintext) and its
    /// media message is queued as a send.
    @Test func pastedFileIsStagedAsCiphertextAndSentWithReturn() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1, messages: 1)
        try await open.showRoomWithRows(open.rooms[0])
        let picture = try TestScratch.newFolder(named: "picture").appending(path: "dot.png")
        try Self.png.write(to: picture)
        let composer = try #require(open.window.pane.composer)
        composer.composer(composer.textView, didPasteAttachments: [.file(picture)], changeCount: 1)

        // Act
        composer.send()
        let kinds = try await open.intentKinds(holding: "sync.sendRoomEvent", orOnceEnded: { await open.commandsSettled() })
        await open.commandsSettled()
        let staged = try Self.stagedFiles(of: open)
        await open.close()

        // Assert
        #expect(kinds.contains("sync.sendRoomEvent"))
        #expect(open.window.statistics.filesSent == 1)
        #expect(composer.attachments.isEmpty)
        #expect(staged.isEmpty == false)
        #expect(staged.allSatisfy { $0 != Self.png })
    }

    /// Long pasted text the user chose to send as a file is sent as a text file.
    @Test func longTextChosenAsAFileIsSentAsATextFile() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1, messages: 1)
        try await open.showRoomWithRows(open.rooms[0])
        let composer = try #require(open.window.pane.composer)

        // Act
        open.window.pane.composer(composer, sendAsFile: String(repeating: "a long line of text\n", count: 4_000))
        let kinds = try await open.intentKinds(holding: "sync.sendRoomEvent", orOnceEnded: { await open.commandsSettled() })
        await open.commandsSettled()
        await open.close()

        // Assert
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

    /// A 1 × 1 PNG.
    static let png = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==")!
}
