import AppKit
import FabricAPI
import FabricAppRole
import FabricCore
import FabricMedia
import FabricStrings
import FabricTestScratch
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing
import UniformTypeIdentifiers

/// Dragging a file out of the Files tab (DESIGN.md 3.26.3): the drag carries a file promise. The test plays the drop's
/// side of it, with no drag session and nothing on the screen: it takes the promise the grid gives when a drag starts,
/// and asks it for the file at a place of the test's own, as a Finder drop does. An encrypted room's file is fetched and
/// decrypted only then, written where the drop said with the received-file mark, and no decrypted copy stays in the
/// account's temporary area; a drag that ends without a drop (cancelled) fetches nothing.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct FilesTabDragOutTests {
    /// Launches with the encrypted document `plan.txt` and shows the Files tab's Documents.
    static func showEncryptedPlan() async throws -> (OpenWindow, FilesTabViewController) {
        let (message, ciphertext) = try FilesTabActionsTests.encryptedPlan()
        let open = try await OpenWindow.launch(rooms: 1, extra: [message]) { scene, _ in
            scene.transport.answer(.get, pathPrefix: "/_matrix/client/v1/media/download/fabric.test/plan", status: 200, bytes: ciphertext)
            scene.transport.answer(.get, pathPrefix: "/_matrix/media/v3/download/fabric.test/plan", status: 200, bytes: ciphertext)
        }
        let tab = try await FilesTabActionsTests.showFilesTab(in: open, count: 0)
        tab.choose(FilesTabSegment.documents)
        await open.scene.settle { tab.shownEntries.count == 1 }
        return (open, tab)
    }

    /// The requests for the file `name` the server was asked.
    static func downloads(of name: String, in open: OpenWindow) -> [String] {
        open.scene.transport.paths.filter { $0.contains("/download/fabric.test/\(name)") }
    }

    /// Asks `promise` for its file at `destination`, as a drop does, and waits for its answer: whether it was written.
    static func drop(_ promise: FilesFilePromise, at destination: URL, in open: OpenWindow) async -> Bool {
        await open.scene.settled {
            await withCheckedContinuation { (written: CheckedContinuation<Bool, Never>) in
                promise.filePromiseProvider(promise, writePromiseTo: destination) { error in written.resume(returning: error == nil) }
            }
        }
    }

    /// An encrypted room's document dropped on a folder: until the drop asks, nothing is downloaded and no decrypted copy
    /// exists; when it asks, the file it named holds the decrypted original, the server was asked for the ciphertext
    /// once, and the account's temporary area holds no decrypted copy afterwards.
    @Test func dragOutWritesTheDecryptedFile() async throws {
        // Arrange
        let (open, tab) = try await Self.showEncryptedPlan()
        let area = open.session.surface.media.temporary
        let folder = try TestScratch.newFolder(named: "drop")

        // Act
        let promise = try #require(tab.dragPromise(at: 0))
        let name = promise.filePromiseProvider(promise, fileNameForType: promise.fileType)
        _ = await open.scene.rest()
        let downloadsBeforeTheDrop = Self.downloads(of: "plan", in: open).count
        let copiesBeforeTheDrop = FilesTabActionsTests.copies(in: area).count
        let destination = folder.appending(path: name, directoryHint: .notDirectory)
        let written = await Self.drop(promise, at: destination, in: open)
        let dropped = try? Data(contentsOf: destination)
        let agent = ReceivedFileSafetyCompositionTests.quarantineAgent(of: destination)
        await open.scene.settle { FilesTabActionsTests.copies(in: area).isEmpty }
        let copiesAfter = FilesTabActionsTests.copies(in: area)
        let downloads = Self.downloads(of: "plan", in: open).count
        let count = open.window.statistics.mediaDraggedOut
        await open.close()

        // Assert
        #expect(name == "plan.txt")
        #expect(promise.fileType == UTType.plainText.identifier)
        #expect(downloadsBeforeTheDrop == 0)
        #expect(copiesBeforeTheDrop == 0)
        #expect(written)
        #expect(dropped == FilesTabActionsTests.original)
        #expect(agent == ReceivedFileMark.agentName)
        #expect(copiesAfter.isEmpty)
        #expect(downloads == 1)
        #expect(count == 1)
    }

    /// A drag that starts and ends without a drop (cancelled, or dropped where nothing takes a file): the grid gave its
    /// promise, nobody asked for the file, and once everything came to rest nothing was downloaded or decrypted.
    @Test func aCancelledDragDownloadsAndDecryptsNothing() async throws {
        // Arrange
        let (open, tab) = try await Self.showEncryptedPlan()
        let area = open.session.surface.media.temporary

        // Act
        var promise = tab.dragPromise(at: 0)
        let started = promise != nil
        promise = nil
        _ = await open.scene.rest()
        let downloads = Self.downloads(of: "plan", in: open).count
        let copies = FilesTabActionsTests.copies(in: area).count
        let count = open.window.statistics.mediaDraggedOut
        await open.close()

        // Assert
        #expect(started)
        #expect(promise == nil)
        #expect(downloads == 0)
        #expect(copies == 0)
        #expect(count == 0)
    }

    /// A file message named `../../` and a right-to-left override before `txt.exe`, of `size` bytes.
    static func hostile(size: Int) -> String {
        #"{"msgtype":"m.file","body":"../../\u202Etxt.exe","url":"mxc://fabric.test/hostile","info":{"mimetype":"application/octet-stream","size":\#(size)}}"#
    }

    /// A file whose name is hostile (a path, a direction override) is promised under its safe name, so the drop target
    /// writes it inside the folder it chose and under the name it shows; the plain file is copied there whole.
    @Test func aHostileNameIsPromisedSafe() async throws {
        // Arrange
        let bytes = Array("plain bytes \(UUID().uuidString)".utf8)
        let message = FilesTabCompositionTests.message("$hostile:fabric.test", Self.hostile(size: bytes.count), at: 300)
        let open = try await OpenWindow.launch(rooms: 1, extra: [message]) { scene, _ in
            scene.transport.answer(.get, pathPrefix: "/_matrix/client/v1/media/download/fabric.test/hostile", status: 200, bytes: bytes)
            scene.transport.answer(.get, pathPrefix: "/_matrix/media/v3/download/fabric.test/hostile", status: 200, bytes: bytes)
        }
        let tab = try await FilesTabActionsTests.showFilesTab(in: open, count: 0)
        tab.choose(FilesTabSegment.documents)
        await open.scene.settle { tab.shownEntries.count == 1 }
        let folder = try TestScratch.newFolder(named: "drop")

        // Act
        let promise = try #require(tab.dragPromise(at: 0))
        let name = promise.filePromiseProvider(promise, fileNameForType: promise.fileType)
        let destination = folder.appending(path: name, directoryHint: .notDirectory)
        let written = await Self.drop(promise, at: destination, in: open)
        let dropped = try? Data(contentsOf: destination)
        let listed = try FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false))
        await open.close()

        // Assert
        #expect(name == "txt.exe")
        #expect(written)
        #expect(dropped == Data(bytes))
        #expect(listed == ["txt.exe"])
    }
}
