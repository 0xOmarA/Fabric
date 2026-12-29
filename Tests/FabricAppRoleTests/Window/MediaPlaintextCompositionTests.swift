import AppKit
import FabricAPI
import FabricAppRole
import FabricCore
import FabricCrypto
import FabricMedia
import FabricPresentation
import FabricSync
import FabricTestScratchTesting
import FabricUI
import Foundation
import Synchronization
import Testing

/// The decrypted copies of encrypted media the person opens live only while something shows them (ES 1.5.6): a viewer
/// window's copy goes when the window closes, every copy goes when the app quits through its real quit path (each
/// account yields, then the composition closes its accounts' viewers and deletes what their media still hold), and a
/// process's folder that a kill left is deleted when the next launch starts its runtime. Each test opens an encrypted
/// file from the timeline as the person does: the scene's server serves the attachment's ciphertext and the app writes
/// the decrypted original into its temporary area (`TMPDIR/Fabric/<pid>/`), which the test reads from outside.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct MediaPlaintextCompositionTests {
    /// The original the peer sent, which only a decrypted copy holds.
    static let original = Data("the report only the room may read \(UUID().uuidString)\n".utf8)

    /// Closing the viewer window that shows the decrypted file deletes it.
    @Test func closingTheViewerDeletesItsDecryptedCopy() async throws {
        let opened = try await Self.openEncryptedFile()
        let open = opened.open
        let copies = Self.copies(in: opened.area)
        let viewer = try #require(open.session.viewing.quickLookShown.first)

        #expect(viewer.window?.title == "report.txt")
        let shown = try #require(viewer.shownURL)
        #expect(try Data(contentsOf: shown) == Self.original)
        viewer.window?.close()
        await open.scene.settle { Self.copies(in: opened.area).isEmpty }
        let after = Self.copies(in: opened.area)
        await open.close()

        #expect(copies.count == 1)
        #expect(after.isEmpty)
    }

    /// The app quits with the viewer still open: once the run ended, the temporary area holds no decrypted copy. From
    /// opening the file to the end of the Quit, nothing lists the temporary folder itself (the user's, shared with every
    /// app and tens of thousands of entries large), only Fabric's own folders.
    @Test func quittingDeletesEveryDecryptedCopy() async throws {
        let opened = try await Self.openEncryptedFile()
        let open = opened.open
        let copies = Self.copies(in: opened.area)
        let rootListingsAtOpen = open.scene.listings.count(of: open.scene.temporary.url)

        let end = await open.scene.quit(open.composition, run: open.run)
        let after = Self.copies(in: opened.area)
        let followed = open.session.surface.media.temporary.openFiles
        let rootListingsAtEnd = open.scene.listings.count(of: open.scene.temporary.url)

        #expect(copies.count == 1)
        #expect(opened.area.directory.deletingLastPathComponent().lastPathComponent == "Fabric")
        #expect(end == .quit)
        #expect(after.isEmpty)
        #expect(followed.isEmpty)
        #expect(rootListingsAtEnd == rootListingsAtOpen)
    }

    /// The account signs out (here: its registry row retires, as a sign-out's journal leaves it) with the viewer open and
    /// a second decrypted copy no window holds (a consumer that never closed it): once its surface closed, neither copy is
    /// left, and the account's media follow none.
    @Test func signingOutDeletesEveryDecryptedCopyOfTheAccount() async throws {
        let opened = try await Self.openEncryptedFile()
        let open = opened.open
        let held = try opened.area.create()
        try Self.original.write(to: held.url)
        let copies = Self.copies(in: opened.area)

        let registry = try #require(open.composition.process?.registry)
        let row = try #require(try await registry.accounts().first { $0.key == open.account.key })
        _ = try await registry.transition(open.account.key, from: row.sequence, to: .retired(.sealingKeyLost))
        await open.scene.settle { Self.copies(in: opened.area).isEmpty }
        let after = Self.copies(in: opened.area)
        let followed = opened.area.openFiles
        await open.close()

        #expect(copies.count == 2)
        #expect(after.isEmpty)
        #expect(followed.isEmpty)
    }

    /// The second click must keep the same pending window. Closing it cancels
    /// the request, even if an encrypted response arrives afterwards.
    @Test func closingAPendingPreviewStopsBothOpens() async throws {
        let started = try await Self.startOpeningEncryptedFile(download: .held)
        let open = started.open
        let viewing = open.session.viewing
        let first = try #require(viewing.quickLookShown.first)
        let row = try SignedOutAccountCompositionTests.mediaRow("$secret:fabric.test", in: open.window)
        open.window.pane.openRow(row, in: open.timelineKey)
        #expect(viewing.quickLookShown.count == 1 && viewing.quickLookShown.first === first)
        #expect(first.shownURL == nil)
        let preview = try #require(first.window)
        let escape = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: preview.windowNumber,
            context: nil, characters: "\u{1B}", charactersIgnoringModifiers: "\u{1B}", isARepeat: false, keyCode: 53)
        preview.sendEvent(try #require(escape))
        #expect(viewing.quickLookShown.isEmpty)
        for path in Self.downloadPaths {
            open.scene.transport.answer(.get, pathPrefix: path, status: 200, bytes: started.ciphertext)
        }
        let answered = await open.scene.rest()
        #expect(answered == .resting)
        #expect(viewing.quickLookShown.isEmpty && first.shownURL == nil)
        #expect(Self.copies(in: started.area).isEmpty && started.area.openFiles.isEmpty)
        await open.close()
    }

    /// The account signs out while the encrypted original it is opening is still downloading, and the download is answered
    /// only afterwards: no decrypted copy is left in the account's temporary area, it follows none, and no viewer opens.
    @Test func signingOutWhileTheFileDownloadsLeavesNoCopyAndNoViewer() async throws {
        let started = try await Self.startOpeningEncryptedFile(download: .held)
        let open = started.open
        let viewing = open.session.viewing
        let registry = try #require(open.composition.process?.registry)
        let row = try #require(try await registry.accounts().first { $0.key == open.account.key })

        _ = try await registry.transition(open.account.key, from: row.sequence, to: .retired(.sealingKeyLost))
        let signedOut = await open.scene.rest()
        for path in Self.downloadPaths {
            open.scene.transport.answer(.get, pathPrefix: path, status: 200, bytes: started.ciphertext)
        }
        let answered = await open.scene.rest()
        let after = Self.copies(in: started.area)
        let followed = started.area.openFiles
        let shown = viewing.quickLookShown.count
        await open.close()

        #expect(signedOut == .resting)
        #expect(answered == .resting)
        #expect(after.isEmpty)
        #expect(followed.isEmpty)
        #expect(shown == 0)
    }

    /// A process killed with a decrypted copy left its folder: the next launch deletes it once its runtime starts.
    @Test func theNextLaunchDeletesWhatAKillLeft() async throws {
        let ended = Mutex<(area: TemporaryPlaintextArea, existed: Bool)?>(nil)

        let open = try await OpenWindow.launch(rooms: 1) { scene, _ in
            let area = TemporaryPlaintextArea(root: scene.temporary.url, processID: .max - 1)
            let left = try area.create()
            try Self.original.write(to: left.url)
            let existed = FileManager.default.fileExists(atPath: left.url.path(percentEncoded: false))
            ended.withLock { $0 = (area, existed) }
        }
        await open.waitUntilOwned()
        let killed = try #require(ended.withLock { $0 })
        let before = killed.existed
        let after = FileManager.default.fileExists(atPath: killed.area.directory.path(percentEncoded: false))
        await open.close()

        #expect(before)
        #expect(!after)
    }

    /// The launch sweep of the account's media cache (ES 1.5.3, 1.10 step 5) runs after the first frame: a file the cache's
    /// index does not know and partial downloads beyond their 1 GiB allowance (a sparse 1.1 GiB `.download`, which takes no
    /// disk) are gone, and the sweep listed only the account's cache folder (and its `tmp/`) and Fabric's own temporary folder; the user's
    /// temporary folder is listed by nothing but the one pass for older builds' folders.
    @Test func theLaunchSweepRemovesOrphansAndExcessPartialsListingOnlyItsOwnFolders() async throws {
        let planted = Mutex<(cache: URL, orphan: URL, partial: URL)?>(nil)

        let open = try await OpenWindow.launch(rooms: 1) { scene, account in
            let cache = scene.paths.account(account.key).mediaCache
            try FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true)
            let orphan = cache.appending(path: String(repeating: "ab", count: 32), directoryHint: .notDirectory)
            try Data("no row names me".utf8).write(to: orphan)
            let partial = cache.appending(path: ".\(String(repeating: "cd", count: 32)).download", directoryHint: .notDirectory)
            FileManager.default.createFile(atPath: partial.path(percentEncoded: false), contents: nil)
            let handle = try FileHandle(forWritingTo: partial)
            try handle.truncate(atOffset: (1 << 30) + (100 << 20))
            try handle.close()
            planted.withLock { $0 = (cache, orphan, partial) }
        }
        await open.waitUntilOwned()
        let files = try #require(planted.withLock { $0 })
        await open.scene.settle {
            !FileManager.default.fileExists(atPath: files.orphan.path(percentEncoded: false))
                && !FileManager.default.fileExists(atPath: files.partial.path(percentEncoded: false))
        }
        let orphanLeft = FileManager.default.fileExists(atPath: files.orphan.path(percentEncoded: false))
        let partialLeft = FileManager.default.fileExists(atPath: files.partial.path(percentEncoded: false))
        let listed = Set(open.scene.listings.folders)
        let allowed: Set<URL> = [files.cache, files.cache.appending(path: "tmp"), open.scene.temporary.folders.fabric, open.scene.temporary.url].reduce(into: []) { $0.insert($1.standardizedFileURL) }
        let rootListings = open.scene.listings.count(of: open.scene.temporary.url)
        await open.close()

        #expect(!orphanLeft)
        #expect(!partialLeft)
        #expect(listed.contains(files.cache.standardizedFileURL))
        #expect(listed.isSubset(of: allowed), "listed \(listed)")
        #expect(rootListings <= 1)
    }

    /// The paths the attachment's ciphertext is downloaded from, authenticated media and the older one.
    static let downloadPaths = ["/_matrix/client/v1/media/download/fabric.test/secret", "/_matrix/media/v3/download/fabric.test/secret"]

    /// Launches with one room holding an encrypted file message whose ciphertext the server serves, opens it from the
    /// timeline and waits until the window has actually handed the decrypted file to Quick Look.
    static func openEncryptedFile() async throws -> OpenedEncryptedFile {
        let started = try await startOpeningEncryptedFile(download: .served)
        let open = started.open
        let viewing = open.session.viewing
        await open.scene.settle { viewing.quickLookShown.first?.shownURL != nil }
        return OpenedEncryptedFile(open: open, area: started.area)
    }

    /// How the server answers the attachment's download.
    enum Download {
        /// With its ciphertext at once.
        case served
        /// Not until the test answers it with `ciphertext`.
        case held
    }

    /// Launches with one room holding an encrypted file message, opens it from the timeline as the person does and
    /// returns once its download was asked for; the server serves the ciphertext as `download` says.
    static func startOpeningEncryptedFile(download: Download) async throws -> (open: OpenWindow, area: TemporaryPlaintextArea, ciphertext: [UInt8]) {
        var sink = MemoryAttachmentSink()
        let encryption = try AttachmentCipher.encrypt(source: MemoryByteSource(data: original), into: &sink)
        let ciphertext = sink.bytes
        let room = try RoomId("!room0:fabric.test")
        let file =
            #"{"url":"mxc://fabric.test/secret","key":{"kty":"oct","key_ops":["encrypt","decrypt"],"alg":"A256CTR","k":"\#(encryption.key.revealJWKKey())","ext":true},"iv":"\#(encryption.ivBase64)","hashes":{"sha256":"\#(encryption.sha256Base64)"},"v":"v2"}"#
        let message = SceneMessage(
            room: room, id: "$secret:fabric.test", type: "m.room.message",
            content: #"{"msgtype":"m.file","body":"report.txt","file":\#(file),"info":{"mimetype":"text/plain","size":\#(original.count)}}"#,
            timestamp: 1_700_000_300_000)
        let open = try await OpenWindow.launch(rooms: 1, extra: [message]) { scene, _ in
            for path in downloadPaths {
                switch download {
                case .served: scene.transport.answer(.get, pathPrefix: path, status: 200, bytes: ciphertext)
                case .held: scene.transport.hold(.get, path)
                }
            }
        }
        let window = open.window
        try await open.showRoomWithRows(open.rooms[0])
        await open.scene.settle { SignedOutAccountCompositionTests.shownMediaRow("$secret:fabric.test", in: window) != nil }
        let row = try SignedOutAccountCompositionTests.mediaRow("$secret:fabric.test", in: window)
        let area = open.session.surface.media.temporary
        window.pane.openRow(row, in: TimelineKey(account: open.account.key, room: open.rooms[0], thread: .main))
        let transport = open.scene.transport
        await open.scene.settle { downloadPaths.contains { transport.count(.get, $0) > 0 } }
        return (open, area, ciphertext)
    }

    /// The files of `area`'s folder holding the original's bytes.
    static func copies(in area: TemporaryPlaintextArea) -> [URL] {
        // A file handed to a viewer sits alone in a folder of its own under its name (`createNamed`), one level down.
        let files = FileManager.default.enumerator(at: area.directory, includingPropertiesForKeys: nil)?.compactMap { $0 as? URL } ?? []
        return files.filter { (try? Data(contentsOf: $0)) == original }
    }
}

/// A launched window with an encrypted file open in its viewer, and the account's temporary area.
struct OpenedEncryptedFile {
    let open: OpenWindow
    /// Where the decrypted copy lives.
    let area: TemporaryPlaintextArea
}
