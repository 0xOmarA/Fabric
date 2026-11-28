import AppKit
import AVKit
import FabricAPI
import FabricCallMedia
import FabricMedia
import FabricPresentation
import FabricTestScratch
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// The Quick Look and AV viewers (ES 1.5.4, 1.8.1): each shows a local file, and closing a viewer deletes the
/// decrypted temporary file it owned while a cache file stays.
@MainActor
@Suite(.scratchDirectory)
struct MediaViewerTests {
    /// A decrypted temporary file holding `bytes`, in a scratch temporary area.
    private func temporaryFile(_ bytes: Data) throws -> TemporaryPlaintext {
        let area = TemporaryPlaintextArea(root: try TestScratch.newFolder(named: "viewer"), processID: 1)
        let file = try area.create()
        try bytes.write(to: file.url)
        return file
    }

    /// Video and audio play in the player and everything else shows in Quick Look, whatever its type.
    @Test func videoAndAudioPlayAndEverythingElseShowsInQuickLook() throws {
        // Arrange
        let kinds: [MediaKind] = [.video, .audio, .image, .file, .sticker]

        // Act
        let viewers = kinds.map(MediaViewing.viewer(for:))

        // Assert
        #expect(viewers == [.player, .player, .quickLook, .quickLook, .quickLook])
    }

    /// A media viewer's player plays through the Mac's speakers only on screen in the shipping app: on screen in a test
    /// process or a suite bundle it is refused (and stays paused), and off screen it stays paused everywhere. This test
    /// process's own standing is the refused one, so a viewer any test shows on screen plays nothing.
    @Test func viewerPlaysOnlyOnScreenInTheShippingApp() {
        // Arrange
        let offscreen = SurfacePresentation.offscreen(SurfaceRecorder())
        let process = SystemDeviceGate.standing(of: .main)

        // Act
        let shipping = AVMediaViewers.playback(of: .onScreen, devices: .allowed)
        let refused = AVMediaViewers.playback(of: .onScreen, devices: .refused)
        let here = AVMediaViewers.playback(of: .onScreen, devices: process)
        let hidden = [SystemDeviceGate.allowed, .refused].map { AVMediaViewers.playback(of: offscreen, devices: $0) }

        // Assert
        #expect(shipping == .plays)
        #expect(refused == .refused)
        #expect(here == .refused)
        #expect(hidden == [.paused, .paused])
    }

    /// An audio file shown by viewers off screen opens its player window, which never reaches the screen, and its
    /// player stays paused and is never counted as refused.
    @Test func offscreenViewerKeepsItsPlayerPaused() throws {
        // Arrange
        let surfaces = SurfaceRecorder()
        let viewers = AVMediaViewers(presentation: .offscreen(surfaces))
        let file = OpenedFile(kind: .audio, title: "voice.m4a", plaintext: .temporary(try temporaryFile(Data("voice".utf8))))

        // Act
        let viewer = viewers.show(file)
        let rate = viewer?.player.rate
        let visible = viewer?.window?.isVisible
        viewers.closeAll()

        // Assert
        #expect(viewer != nil)
        #expect(rate == 0)
        #expect(visible == false)
        #expect(viewers.refusedPlays == 0)
    }

    /// A Quick Look window previews the local file it was given, and closing it deletes the decrypted temporary
    /// file and tells its owner once.
    @Test func quickLookWindowPreviewsTheFileAndDeletesItsPlaintextOnClose() throws {
        // Arrange
        let temporary = try temporaryFile(Data("report".utf8))
        let file = OpenedFile(kind: .file, title: "report.txt", plaintext: .temporary(temporary))
        var closed = 0
        let controller = QuickLookWindowController(file: file) { _ in closed += 1 }

        // Act
        let shown = controller?.shownURL
        let existedBefore = FileManager.default.fileExists(atPath: temporary.url.path(percentEncoded: false))
        controller?.window?.close()
        let existsAfter = FileManager.default.fileExists(atPath: temporary.url.path(percentEncoded: false))

        // Assert
        #expect(shown == temporary.url)
        #expect(controller?.window?.title == "report.txt")
        #expect(existedBefore)
        #expect(!existsAfter)
        #expect(closed == 1)
    }

    /// The player window plays the file's URL, pauses and detaches the player when it closes, and deletes a
    /// temporary file it owned; a cache file is left where it is.
    @Test func playerWindowReleasesItsTemporaryFileOnCloseAndLeavesCacheFilesAlone() throws {
        // Arrange
        let temporary = try temporaryFile(Data("not really a movie".utf8))
        let cached = try TestScratch.newFolder(named: "cache").appending(path: "kept.mov")
        try Data("cached".utf8).write(to: cached)
        var closed = 0
        let owned = AVMediaViewerController(file: OpenedFile(kind: .video, title: "clip", plaintext: .temporary(temporary))) { _ in closed += 1 }
        let kept = AVMediaViewerController(file: OpenedFile(kind: .video, title: "kept", plaintext: .cacheFile(cached))) { _ in closed += 1 }

        // Act
        let played = owned?.playedURL
        owned?.window?.close()
        kept?.window?.close()
        let temporaryExists = FileManager.default.fileExists(atPath: temporary.url.path(percentEncoded: false))
        let cacheExists = FileManager.default.fileExists(atPath: cached.path(percentEncoded: false))

        // Assert
        #expect(played == temporary.url)
        #expect(owned?.playerView.player == nil)
        #expect(!temporaryExists)
        #expect(cacheExists)
        #expect(closed == 2)
    }

    /// Each distinct cause of a failure to open has its own explanation, so a network error never reads as a
    /// damaged file and a hash mismatch never as a full disk.
    @Test func everyDistinctOpenFailureExplainsItself() throws {
        // Arrange
        let failures: [MediaOpenFailure] = [
            .noSource, .unavailable(.network(.localFault(.unclassifiedTransportOutcome))), .unavailable(.tooLarge),
            .unavailable(.notYetUploaded), .unavailable(.hashMismatch), .unavailable(.decryptionFailed(.malformedKey)),
            .unavailable(.storage(.full)), .interrupted, .unavailable(.network(.rejected(.notFound, status: 404))),
        ]

        // Act
        let explanations = failures.map(\.explanation)

        // Assert
        #expect(Set(explanations).count == failures.count)
        #expect(explanations.allSatisfy { !$0.isEmpty })
        #expect(MediaOpenFailure.undecryptable(.decryption(.malformedKey)).explanation == MediaOpenFailure.unavailable(.decryptionFailed(.cipher)).explanation)
    }

    /// Bytes in memory are not a file any viewer can read: no window is made for them and their plaintext is
    /// released.
    @Test func plaintextInMemoryIsNotShownByAnyViewer() throws {
        // Arrange
        let file = OpenedFile(kind: .image, title: "memory", plaintext: .memory(Data("bytes".utf8)))

        // Act
        let quickLook = QuickLookWindowController(file: file) { _ in }
        let player = AVMediaViewerController(file: file) { _ in }

        // Assert
        #expect(file.url == nil)
        #expect(quickLook == nil)
        #expect(player == nil)
    }
}
