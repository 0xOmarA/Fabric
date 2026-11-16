import AppKit
import FabricAPI
import FabricAppRole
import FabricCore
import FabricMedia
import FabricPresentation
import FabricStrings
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// Received files in the production window (hostile-input audit A5 and its media findings): every file Fabric writes
/// where the person or another app can open it carries the quarantine mark (Save…, the file Quick Look reads and hands to
/// Open With); the name offered for saving is the name the card shows; a file macOS would run asks before it opens; and
/// web content sent as an image never reaches Quick Look. The save panel and the prompts are the scene's stand-ins, the
/// viewers stay off screen: nothing opens another app or launches a file.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct ReceivedFileSafetyCompositionTests {
    /// The quarantine agent of the file at `url`, read afresh from the file system.
    static func quarantineAgent(of url: URL) -> String? {
        let fresh = URL(fileURLWithPath: url.path(percentEncoded: false))
        return (try? fresh.resourceValues(forKeys: [.quarantinePropertiesKey]))?.quarantineProperties?["LSQuarantineAgentName"] as? String
    }

    /// A plain file message `id` with `content`, whose bytes the server serves under `media`.
    static func launch(_ id: String, content: String, media: String, bytes: [UInt8]) async throws -> OpenWindow {
        let message = FilesTabCompositionTests.message(id, content, at: 300)
        return try await OpenWindow.launch(rooms: 1, extra: [message]) { scene, _ in
            scene.transport.answer(.get, pathPrefix: "/_matrix/client/v1/media/download/fabric.test/\(media)", status: 200, bytes: bytes)
            scene.transport.answer(.get, pathPrefix: "/_matrix/media/v3/download/fabric.test/\(media)", status: 200, bytes: bytes)
        }
    }

    /// The audit's file (`filename` "a.pdf", `body` "a.terminal") and a body padded with 200 spaces and a zero-width
    /// space before `.terminal`.
    static var namedFiles: [SceneMessage] {
        let padded = "Q3 report" + String(repeating: " ", count: 200) + "\\u200B.terminal"
        return [
            FilesTabCompositionTests.message(
                "$a:fabric.test", #"{"msgtype":"m.file","filename":"a.pdf","body":"a.terminal","url":"mxc://fabric.test/a","info":{"mimetype":"application/pdf"}}"#,
                at: 300),
            FilesTabCompositionTests.message("$b:fabric.test", #"{"msgtype":"m.file","body":"\#(padded)","url":"mxc://fabric.test/b"}"#, at: 301),
        ]
    }

    /// A `.command` file's content.
    static let command = #"{"msgtype":"m.file","body":"run.command","url":"mxc://fabric.test/run"}"#

    /// An SVG that runs a script.
    static let svg = Array(#"<svg xmlns="http://www.w3.org/2000/svg"><script>alert(1)</script></svg>"#.utf8)

    /// The SVG sent as `photo.png` with `image/png`.
    static let svgAsPhoto = #"{"msgtype":"m.file","body":"photo.png","url":"mxc://fabric.test/svg","info":{"mimetype":"image/png","size":\#(svg.count)}}"#

    /// Opens the media row of `id` in the window's first room as a click does.
    static func openRow(_ id: String, in open: OpenWindow) async throws {
        let window = open.window
        try await open.showRoomWithRows(open.rooms[0])
        await open.scene.settle { SignedOutAccountCompositionTests.shownMediaRow(id, in: window) != nil }
        let row = try SignedOutAccountCompositionTests.mediaRow(id, in: window)
        window.pane.openRow(row, in: TimelineKey(account: open.account.key, room: open.rooms[0], thread: .main))
    }

    /// Save… of an encrypted document writes the file the save panel chose with the quarantine mark, Fabric as its agent.
    @Test func savedFileCarriesTheQuarantineMark() async throws {
        // Arrange
        let (message, ciphertext) = try FilesTabActionsTests.encryptedPlan()
        let open = try await OpenWindow.launch(rooms: 1, extra: [message]) { scene, _ in
            scene.transport.answer(.get, pathPrefix: "/_matrix/client/v1/media/download/fabric.test/plan", status: 200, bytes: ciphertext)
            scene.transport.answer(.get, pathPrefix: "/_matrix/media/v3/download/fabric.test/plan", status: 200, bytes: ciphertext)
        }
        let tab = try await FilesTabActionsTests.showFilesTab(in: open, count: 0)
        tab.choose(FilesTabSegment.documents)
        await open.scene.settle { tab.shownEntries.count == 1 }
        let entry = try #require(tab.shownEntries.first)

        // Act
        tab.perform(.save, on: entry)
        await open.scene.settle { open.window.statistics.mediaSaved == 1 }
        let saved = try? Data(contentsOf: open.scene.exportFile)
        let agent = Self.quarantineAgent(of: open.scene.exportFile)
        await open.close()

        // Assert
        #expect(saved == FilesTabActionsTests.original)
        #expect(agent == ReceivedFileMark.agentName)
    }

    /// The decrypted copy Quick Look reads, which its Open With hands to another app, carries the mark.
    @Test func theFileQuickLookReadsCarriesTheQuarantineMark() async throws {
        // Arrange
        let opened = try await MediaPlaintextCompositionTests.openEncryptedFile()
        let open = opened.open

        // Act
        let viewer = try #require(open.session.viewing.quickLookShown.first)
        let shown = try #require(viewer.shownURL)
        let agent = Self.quarantineAgent(of: shown)
        await open.close()

        // Assert
        #expect(agent == ReceivedFileMark.agentName)
    }

    /// The audit's file: `filename` "a.pdf", `body` "a.terminal". The Files tab shows and offers "a.pdf", the name on
    /// the card, never the body's `.terminal`; a body padded with spaces and an invisible character before its extension
    /// shows and saves under one cleaned name.
    @Test func theNameOfferedIsTheNameOnTheCard() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1, extra: Self.namedFiles)
        let tab = try await FilesTabActionsTests.showFilesTab(in: open, count: 0)
        tab.choose(FilesTabSegment.documents)
        await open.scene.settle { tab.shownEntries.count == 2 }

        // Act
        let offered = tab.shownEntries.map(\.saveName)
        let warnings = tab.shownEntries.map(\.warning)
        await open.close()

        // Assert
        #expect(offered.sorted() == ["Q3 report .terminal", "a.pdf"])
        #expect(warnings.compactMap(\.self).count == 1)
    }

    /// Opening a `.command` file asks first: cancelled, nothing is fetched or shown; confirmed, it opens.
    @Test func openingAFileThatRunsAsksFirst() async throws {
        // Arrange
        let open = try await Self.launch("$run:fabric.test", content: Self.command, media: "run", bytes: Array("#!/bin/sh\necho hi\n".utf8))
        let prompts = open.scene.prompts

        // Act
        prompts.confirmation = .cancelled
        try await Self.openRow("$run:fabric.test", in: open)
        _ = await open.scene.rest()
        let askedFirst = prompts.confirmations.count
        let openedWhenCancelled = open.window.statistics.mediaOpens
        let fetchedWhenCancelled = open.scene.transport.paths.filter { $0.contains("fabric.test/run") }.count
        prompts.confirmation = .confirmed
        try await Self.openRow("$run:fabric.test", in: open)
        await open.scene.settle { open.window.statistics.mediaFilesOpened == 1 }
        let question = prompts.confirmations.last
        await open.close()

        // Assert
        #expect(askedFirst == 1)
        #expect(openedWhenCancelled == 0)
        #expect(fetchedWhenCancelled == 0)
        #expect(prompts.confirmations.count == 2)
        #expect(question?.message == "Open “run.command”?")
    }

    /// An SVG sent as `photo.png` with `image/png`: opening it shows nothing and says why; Quick Look gets no file.
    @Test func webContentSentAsAnImageNeverReachesQuickLook() async throws {
        // Arrange
        let open = try await Self.launch("$svg:fabric.test", content: Self.svgAsPhoto, media: "svg", bytes: Self.svg)

        // Act
        try await Self.openRow("$svg:fabric.test", in: open)
        await open.scene.settle { open.window.statistics.mediaOpenFailures == 1 }
        let shown = open.session.viewing.quickLookShown.count
        let told = open.scene.prompts.informations
        await open.close()

        // Assert
        #expect(shown == 0)
        #expect(told == [L10n.mediaOpenWebContent()])
    }
}
