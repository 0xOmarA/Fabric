import AppKit
import FabricComponents
import FabricAppRole
import FabricCore
import FabricPresentation
import FabricTestHarness
import FabricTestScratch
import FabricTestScratchTesting
import FabricUI
import Foundation
import ImageIO
import Testing

/// Media through the app as it ships (PLAN W15.2; trace row CAP-media): Alice's app composed from its composition root
/// signs in through its sign-in form, and Bob is a nio client of the same server with nio's media commands. Each test
/// names its capability first: an upload Alice sends from the composer's Photos…, and a download of the image Bob sent.
///
/// What Alice uploads is read where another client sees it: tuwunel's `/messages` as Bob, nio's own sync, and the bytes
/// nio downloads through the authenticated media endpoint. What Bob sends is read where Alice sees it: the media row of
/// her timeline, the original her app fetched through the listener, and the viewer it opened.
///
/// Breakage (recorded 2026-11-09): with the composer's file sends unwired (`MainWindowController.sendFiles` sends none
/// of its files) the upload test fails before Alice's image is placed; with the account's media helper unwired from the
/// composition root (`AccountHelpers.run()` no longer runs `media.run`) the download test fails before Quick Look
/// opens. With Photos… asking the open panel for any file (`ComposerSurfaceView`'s Add menu passing `visual` false;
/// recorded 2026-11-10) the upload test fails at the attach, which checks the flag the chooser was asked with.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct MediaCapabilityTests {
    /// A 3 × 2 RGBA PNG: six differently coloured pixels.
    static let picture = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAMAAAACCAYAAACddGYaAAAAF0lEQVR42mP4z8DwHwwZ/v8HIyABZgEAqm8O8mlKjeQAAAAASUVORK5CYII=")!

    /// Alice chooses a picture from the composer's Add › Photos… and presses Return: tuwunel holds her `m.image` with
    /// the file's name, its PNG type and its 3 × 2 size, nio receives the same event and downloads a 3 × 2 PNG of the
    /// declared size, and her own timeline shows the image row under that event.
    @Test(arguments: HomeserverKind.allCases) func mediaUploadFromPhotosReachesNioAsAnImageItDownloads(on server: HomeserverKind) async throws {
        try await CapabilityScenario.run(on: server) { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob", extensions: CapabilityServer.mediaExtensions)
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let room = try await bob.createRoom(named: "Photos", members: [alice])
            let app = try await scenario.launchApp()
            _ = try await app.signIn(alice)
            try await app.open(room)
            let file = try Self.write(Self.picture, named: "dots.png")

            // Act
            try await app.attach([file], photos: true)
            try await app.pressReturn()
            try await app.settle("Alice's image placed in her timeline") {
                (try? app.shownMedia().contains { $0.sender == alice.userID }) == true
            }

            // Assert
            let images = try await scenario.server.contentHistory(of: room, as: bob.account).filter { $0.type == "m.room.message" }
            let received = try await bob.roomEvents(in: room).filter { $0.type == "m.room.message" }
            let shown = try app.shownMedia().filter { $0.sender == alice.userID }
            #expect(images.map(\.sender) == [alice.userID])
            #expect(images.map(\.content["msgtype"]) == ["m.image"])
            #expect(images.map(\.content["filename"]) == ["dots.png"])
            #expect(images.map(\.content["info.mimetype"]) == ["image/png"])
            #expect(images.map { $0.content.integer("info.w") } == [3])
            #expect(images.map { $0.content.integer("info.h") } == [2])
            #expect(received.map(\.event) == images.map(\.event))
            #expect(shown.map(\.event) == images.map(\.event))
            #expect(shown.map(\.kind) == [.image])
            let url = try #require(images.first?.content["url"])
            let fetched = try await bob.fetchMedia(url)
            #expect(images.map { $0.content.integer("info.size") } == [Int64(fetched.count)])
            #expect(Self.pixels(of: fetched) == PixelSize(width: 3, height: 2))
        }
    }

    /// Bob uploads a picture from nio and sends it as an `m.image`: Alice's open timeline shows Bob's image row with its
    /// name and URI, and opening it shows it in Fabric's own viewer inside the window (DESIGN.md C71), never Quick Look,
    /// with the original her app downloaded through the authenticated media endpoint, byte for byte what Bob uploaded.
    @Test(arguments: HomeserverKind.allCases) func mediaDownloadOfNiosImageShowsItsRowAndOpensItsOriginal(on server: HomeserverKind) async throws {
        try await CapabilityScenario.run(on: server) { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob", extensions: CapabilityServer.mediaExtensions)
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let room = try await bob.createRoom(named: "Photos", members: [alice])
            let app = try await scenario.launchApp()
            _ = try await app.signIn(alice)
            try await app.open(room)
            let url = try await bob.uploadMedia(at: try Self.write(Self.picture, named: "sunrise.png"), contentType: "image/png")

            // Act
            let sent = try await bob.sendMedia(
                CapabilityMediaMessage(
                    messageType: "m.image", name: "sunrise.png", url: url, mimeType: "image/png", size: Int64(Self.picture.count), width: 3, height: 2),
                to: room)
            try await app.settle("Bob's image in Alice's timeline") { (try? app.shownMedia().contains { $0.event == sent }) == true }
            try await app.openMedia(sent)
            let viewing = try app.session.viewing
            let window = try app.window.window
            try await app.settle("the image's original in the viewer") { MediaViewer.showing(in: window)?.view.showsOriginal == true }

            // Assert
            let shown = try app.shownMedia().filter { $0.sender == bob.user }
            let media = try #require(url.split(separator: "/").last.map(String.init))
            let downloads = try await app.listener.finishedLog { $0.method == "GET" && $0.path.contains("/media/download/") && $0.path.hasSuffix(media) }
            #expect(shown == [ShownMedia(event: sent, sender: bob.user, kind: .image, name: "sunrise.png", url: url)])
            #expect(!downloads.isEmpty)
            #expect(downloads.allSatisfy { $0.status == 200 && $0.accessToken != nil })
            #expect(viewing.quickLookWindows == 0 && viewing.playerWindows == 0)
            #expect(MediaViewer.showing(in: window)?.view.title.stringValue == "sunrise.png")
            #expect(!app.cachedFiles(holding: Self.picture).isEmpty)
        }
    }

    /// Writes `bytes` to a new file named `name` in the test's scratch folder.
    static func write(_ bytes: Data, named name: String) throws -> URL {
        let file = try TestScratch.newFolder(named: "files").appending(path: name, directoryHint: .notDirectory)
        try bytes.write(to: file)
        return file
    }

    /// The pixel size ImageIO decodes from `bytes`, `nil` for bytes that are not an image.
    static func pixels(of bytes: Data) -> PixelSize? {
        guard let source = CGImageSourceCreateWithData(bytes as CFData, nil), let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            return nil
        }
        return PixelSize(width: image.width, height: image.height)
    }
}

/// An image's size in pixels.
struct PixelSize: Sendable, Equatable {
    /// The width.
    let width: Int
    /// The height.
    let height: Int
}
