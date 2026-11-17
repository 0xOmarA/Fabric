import AppKit
import FabricAPI
import FabricAccount
import FabricAppRole
import FabricCore
import FabricMedia
import FabricStrings
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing
import UniformTypeIdentifiers

/// Share on a Files tab item (DESIGN.md 3.26.3): the item's menu holds the Share submenu before Show in Conversation. The
/// sharing picker is the scene's stand-in, so nothing opens; the test plays the chosen service: it asks the shared file
/// for its bytes (`load`) and ends it (`end`) as the service's done or cancel does. An encrypted room's file is fetched
/// and decrypted only when a service asks, under its safe file name, and no decrypted copy stays once the service ended,
/// the menu closed without a service, or the account's media closed.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct FilesTabShareTests {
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

    /// A picture sent as "IMG_31be47" with `image/png`, as phones send it.
    static func pictureWithoutExtension() -> SceneMessage {
        FilesTabCompositionTests.message(
            "$img:fabric.test", #"{"msgtype":"m.image","body":"IMG_31be47","url":"mxc://fabric.test/img","info":{"mimetype":"image/png","size":3000,"w":64,"h":48}}"#,
            at: 300)
    }

    /// The requests for the plan the server was asked.
    static func downloads(in open: OpenWindow) -> Int {
        open.scene.transport.paths.filter { $0.contains("/download/fabric.test/plan") }.count
    }

    /// Every file under `area`'s folder, its subfolders included, that holds the original's bytes.
    static func copies(in area: TemporaryPlaintextArea) -> [URL] {
        guard let walk = FileManager.default.enumerator(at: area.directory, includingPropertiesForKeys: nil) else {
            return []
        }
        return walk.compactMap { $0 as? URL }.filter { (try? Data(contentsOf: $0)) == FilesTabActionsTests.original }
    }

    /// Asks `file` for its bytes as a chosen service does, and waits for its answer.
    static func load(_ file: SharedFile, in open: OpenWindow) async -> URL? {
        await open.scene.settled {
            await withCheckedContinuation { (loaded: CheckedContinuation<URL?, Never>) in
                file.load { url in loaded.resume(returning: url) }
            }
        }
    }

    /// A picture sent as "IMG_31be47" with `image/png` (row C8) is shared named "IMG_31be47.png" and typed as a PNG, so
    /// the app a service hands it to opens it as a picture; the Files tab labels it by the name it was sent with.
    @Test func aPictureSentWithoutAnExtensionIsSharedNamedAndTypedAsAPicture() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1, extra: [Self.pictureWithoutExtension()])
        let tab = try await FilesTabActionsTests.showFilesTab(in: open, count: 0)
        tab.choose(FilesTabSegment.photosAndVideos)
        await open.scene.settle { tab.shownEntries.count == 1 }
        let entry = try #require(tab.shownEntries.first)

        // Act
        _ = tab.mediaMenu(for: entry)
        let file = try #require(open.scene.sharing.files.last)
        await open.close()

        // Assert
        #expect(file.name == "IMG_31be47.png")
        #expect(file.type == UTType.png.identifier)
        #expect(entry.shownName == "IMG_31be47")
    }

    /// The menu offers Share before Show in Conversation; building it fetches nothing. A chosen service's request gets
    /// the decrypted original under its file name, the server was asked for the ciphertext once, and once the service is
    /// done the decrypted copy is gone.
    @Test func shareDecryptsOnlyWhenAServiceAsksAndRemovesTheCopyAfter() async throws {
        // Arrange
        let (open, tab) = try await Self.showEncryptedPlan()
        let area = open.session.surface.media.temporary
        let entry = try #require(tab.shownEntries.first)

        // Act
        let titles = tab.mediaMenu(for: entry).items.map(\.title)
        let file = try #require(open.scene.sharing.files.last)
        _ = await open.scene.rest()
        let askedBeforeTheService = file.state.asked
        let downloadsBeforeTheService = Self.downloads(in: open)
        let copiesBeforeTheService = Self.copies(in: area).count
        let url = await Self.load(file, in: open)
        let shared = url.flatMap { try? Data(contentsOf: $0) }
        let agent = url.flatMap(ReceivedFileSafetyCompositionTests.quarantineAgent(of:))
        let copiesWhileShared = Self.copies(in: area).count
        file.end()
        let copiesAfter = Self.copies(in: area)
        let left = (try? FileManager.default.contentsOfDirectory(atPath: area.directory.path(percentEncoded: false))) ?? []
        let downloads = Self.downloads(in: open)
        let count = open.window.statistics.mediaShared
        await open.close()

        // Assert
        #expect(titles.suffix(2) == [StandInSharing.title, L10n.filesTabShowInConversation()], "\(titles)")
        #expect(file.name == "plan.txt" && file.type == UTType.plainText.identifier)
        #expect(!askedBeforeTheService)
        #expect(downloadsBeforeTheService == 0)
        #expect(copiesBeforeTheService == 0)
        #expect(url?.lastPathComponent == "plan.txt")
        #expect(shared == FilesTabActionsTests.original)
        #expect(agent == ReceivedFileMark.agentName)
        #expect(copiesWhileShared == 1)
        #expect(copiesAfter.isEmpty)
        #expect(left.isEmpty, "\(left)")
        #expect(downloads == 1)
        #expect(count == 1)
    }

    /// The menu closed without a service (or the picker reported none chosen): the file ends unasked, and nothing was
    /// downloaded or decrypted.
    @Test func noServiceChosenDownloadsAndDecryptsNothing() async throws {
        // Arrange
        let (open, tab) = try await Self.showEncryptedPlan()
        let area = open.session.surface.media.temporary
        let entry = try #require(tab.shownEntries.first)

        // Act
        _ = tab.mediaMenu(for: entry)
        let file = try #require(open.scene.sharing.files.last)
        file.end()
        _ = await open.scene.rest()
        let downloads = Self.downloads(in: open)
        let copies = Self.copies(in: area).count
        let lateLoad = await Self.load(file, in: open)
        await open.close()

        // Assert
        #expect(downloads == 0)
        #expect(copies == 0)
        #expect(lateLoad == nil)
    }

    /// A service that is cancelled while the file is still being fetched: the copy that arrives afterwards is removed at
    /// once, and the service gets nothing.
    @Test func aServiceCancelledWhileTheFileIsFetchedKeepsNoCopy() async throws {
        // Arrange
        let (open, tab) = try await Self.showEncryptedPlan()
        let area = open.session.surface.media.temporary
        let entry = try #require(tab.shownEntries.first)
        _ = tab.mediaMenu(for: entry)
        let file = try #require(open.scene.sharing.files.last)
        let answered = SceneOutcome<URL?>()

        // Act
        file.load { url in answered.value = .some(url) }
        file.end()
        await open.scene.settle { answered.value != nil }
        await open.scene.settle { open.window.statistics.mediaShared == 1 }
        let copies = Self.copies(in: area)
        let left = (try? FileManager.default.contentsOfDirectory(atPath: area.directory.path(percentEncoded: false))) ?? []
        await open.close()

        // Assert
        #expect(answered.value == .some(nil))
        #expect(copies.isEmpty)
        #expect(left.isEmpty, "\(left)")
    }

    /// The account's media close (a sign-out's registry row retiring) while a service still holds the shared copy: the
    /// copy and its folder are gone.
    @Test func signingOutDeletesASharedCopy() async throws {
        // Arrange
        let (open, tab) = try await Self.showEncryptedPlan()
        let area = open.session.surface.media.temporary
        let entry = try #require(tab.shownEntries.first)
        _ = tab.mediaMenu(for: entry)
        let file = try #require(open.scene.sharing.files.last)
        _ = await Self.load(file, in: open)
        let copiesWhileShared = Self.copies(in: area).count

        // Act
        let registry = try #require(open.composition.process?.registry)
        let row = try #require(try await registry.accounts().first { $0.key == open.account.key })
        _ = try await registry.transition(open.account.key, from: row.sequence, to: .retired(.sealingKeyLost))
        await open.scene.settle { Self.copies(in: area).isEmpty }
        let after = Self.copies(in: area)
        await open.close()

        // Assert
        #expect(copiesWhileShared == 1)
        #expect(after.isEmpty)
    }
}
