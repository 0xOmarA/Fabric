import AppKit
import FabricAPI
import FabricCore
import FabricMedia
import FabricProtocol
import FabricTestScratch
import FabricTestScratchTesting
import FabricTestTime
import FabricUI
import Foundation
import ImageIO
import Synchronization
import Testing

/// A picture Fabric has shown is kept (ES 1.5.3): its second showing at the same size asks the server nothing, a larger
/// showing draws what is kept at once and sharpens when the larger size arrives, and what is kept survives a relaunch.
/// Each test counts the requests a recording server saw at each step.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct PictureKeepingTests {
    /// A person's picture, as a conversation shows it (36 pt at 2x) and as their profile card shows it (72 pt at 2x).
    static let person = try! MxcUri("mxc://example.org/alice-face")
    /// A picture in a message.
    static let picture = try! MxcUri("mxc://example.org/beach")

    /// Panel-sized pictures (512 × 512, about 1 MiB each) of more people than the 32 MiB cap holds come in: what is kept
    /// stays under the cap, the least recently used going first, and a picture read just before stays (R15 review).
    @Test func theKeptBytesStayUnderTheCapWhenPanelSizedPicturesComeIn() throws {
        // Arrange
        let kept = KeptPictures()
        let panel = try Self.image(side: 512)
        let cost = panel.bytesPerRow * panel.height
        let fit = KeptPictures.byteCap / cost
        let people = try (0..<(fit + 8)).map { try MxcUri("mxc://example.org/person-\($0)") }
        for person in people.prefix(fit) {
            kept.keep(panel, for: person)
        }
        let full = (count: kept.count, bytes: kept.bytes)

        // Act
        _ = kept.picture(of: people[0])
        for person in people.dropFirst(fit) {
            kept.keep(panel, for: person)
        }

        // Assert
        #expect(cost >= 512 * 512 * 3)
        #expect(full.count == fit)
        #expect(full.bytes == fit * cost)
        #expect(kept.bytes <= KeptPictures.byteCap)
        #expect(kept.count == fit)
        #expect(kept.picture(of: people[0]) != nil)
        #expect(kept.picture(of: people[1]) == nil)
        #expect(kept.picture(of: people[fit + 7]) != nil)
    }

    /// A memory warning purges the decoded-image cache, and the kept pictures that follow it are emptied with it; the app
    /// hidden halves them (R15 review).
    @Test func aMemoryWarningEmptiesTheKeptPictures() async throws {
        // Arrange
        let decoded = DecodedImageCache()
        let warned = KeptPictures(following: decoded.purges)
        let hidden = KeptPictures(following: decoded.purges)
        let panel = try Self.image(side: 512)
        for index in 0..<20 {
            warned.keep(panel, for: try MxcUri("mxc://example.org/warned-\(index)"))
        }
        let before = warned.count

        // Act
        await decoded.purge(.warning)
        let afterWarning = warned.count
        for index in 0..<20 {
            hidden.keep(panel, for: try MxcUri("mxc://example.org/hidden-\(index)"))
        }
        await decoded.purge(.appHidden)

        // Assert
        #expect(before == 20)
        #expect(afterWarning == 0)
        #expect(hidden.bytes <= KeptPictures.byteCap / 2)
        #expect(hidden.count > 0 && hidden.count < 20)
    }

    /// An opaque square picture of `side` pixels a side, decoded from a 32-bit BMP as a picture the window was handed.
    static func image(side: Int) throws -> CGImage {
        let pixels = side * side * 4
        let fields = [(54 + pixels, 4), (0, 4), (54, 4), (40, 4), (side, 4), (side, 4), (1, 2), (32, 2), (0, 4), (pixels, 4), (2_835, 4), (2_835, 4), (0, 4), (0, 4)]
        let header = fields.flatMap { value, bytes in (0..<bytes).map { UInt8(truncatingIfNeeded: value >> (8 * $0)) } }
        let bmp = Data(Array("BM".utf8) + header + [UInt8](repeating: 0x80, count: pixels))
        let source = try #require(CGImageSourceCreateWithData(bmp as CFData, nil))
        return try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
    }

    /// The conversation shows a person's picture, then shows it again: the second showing asks the server nothing.
    @Test func secondShowingOfAPersonsPictureAsksTheServerNothing() async throws {
        // Arrange
        let rig = try PictureRig.make()
        let avatars = try #require(await MediaSourceBuilding.built(in: rig.time.activity) { RepositoryRoomAvatars(repository: rig.repository) })
        let first = avatars.subscribe(Self.person, pixels: 72) { _ in }
        await rig.time.settle()
        let firstRequests = rig.transfers.paths
        avatars.release(first)
        await rig.time.settle()

        // Act
        let shown = Mutex(0)
        _ = avatars.subscribe(Self.person, pixels: 72) { _ in shown.withLock { $0 += 1 } }
        await rig.time.settle()

        // Assert
        #expect(firstRequests.count == 1, "first showing asked: \(firstRequests)")
        #expect(rig.transfers.paths.count == firstRequests.count, "second showing asked: \(Array(rig.transfers.paths.dropFirst(firstRequests.count)))")
        #expect(shown.withLock { $0 } == 1)
    }

    /// The conversation showed a person's picture; their profile card then opens: the card is handed that picture before
    /// `subscribe` returns, so its first frame holds it, and the larger size follows.
    @Test func profileCardsFirstFrameHoldsThePictureTheConversationShowed() async throws {
        // Arrange
        let rig = try PictureRig.make()
        let kept = KeptPictures()
        let avatars = try #require(await MediaSourceBuilding.built(in: rig.time.activity) { RepositoryRoomAvatars(repository: rig.repository, kept: kept) })
        _ = avatars.subscribe(Self.person, pixels: 72) { _ in }
        await rig.time.settle()
        let card = try #require(await MediaSourceBuilding.built(in: rig.time.activity) { ProfilePhotoImages(repository: rig.repository, kept: kept) })
        let delivered = Mutex(0)

        // Act
        _ = card.subscribe(Self.person, pixels: 144) { _ in delivered.withLock { $0 += 1 } }
        let inTheFirstFrame = delivered.withLock { $0 }
        await rig.time.settle()

        // Assert
        #expect(inTheFirstFrame == 1, "the card's first frame had no picture")
        #expect(delivered.withLock { $0 } == 2, "the larger size did not follow")
    }

    /// The profile card shows a person's picture twice: the second showing asks the server nothing.
    @Test func secondProfileCardAsksTheServerNothing() async throws {
        // Arrange
        let rig = try PictureRig.make()
        let card = try #require(await MediaSourceBuilding.built(in: rig.time.activity) { ProfilePhotoImages(repository: rig.repository) })
        let first = card.subscribe(Self.person, pixels: 144) { _ in }
        await rig.time.settle()
        let firstRequests = rig.transfers.paths
        card.release(first)
        await rig.time.settle()

        // Act
        let shown = Mutex(0)
        _ = card.subscribe(Self.person, pixels: 144) { _ in shown.withLock { $0 += 1 } }
        let inTheFirstFrame = shown.withLock { $0 }
        await rig.time.settle()

        // Assert
        #expect(rig.transfers.paths.count == firstRequests.count, "first: \(firstRequests); second: \(Array(rig.transfers.paths.dropFirst(firstRequests.count)))")
        #expect(inTheFirstFrame == 1, "the second card's first frame had no picture")
    }

    /// A message's picture is shown, let go and shown again: the second showing asks the server nothing.
    @Test func secondShowingOfAMessagePictureAsksTheServerNothing() async throws {
        // Arrange
        let rig = try PictureRig.make()
        let request = try Self.messagePicture()
        let first = await rig.repository.subscribe(request, for: MediaConsumer())
        await rig.time.settle()
        let firstRequests = rig.transfers.paths
        await rig.repository.release(first)
        await rig.time.settle()

        // Act
        let second = await rig.repository.subscribe(request, for: MediaConsumer())
        await rig.time.settle()
        await rig.repository.release(second)

        // Assert
        #expect(firstRequests.count == 1, "first showing asked: \(firstRequests)")
        #expect(rig.transfers.paths.count == firstRequests.count, "second showing asked: \(Array(rig.transfers.paths.dropFirst(firstRequests.count)))")
    }

    /// The person's picture and the message's picture are shown, then Fabric starts again over the same cache: neither
    /// asks the server again.
    @Test func keptPicturesSurviveARelaunch() async throws {
        // Arrange
        let root = try TestScratch.newFolder(named: "picture-keeping")
        let before = try PictureRig.make(root: root)
        let avatars = try #require(await MediaSourceBuilding.built(in: before.time.activity) { RepositoryRoomAvatars(repository: before.repository) })
        _ = avatars.subscribe(Self.person, pixels: 72) { _ in }
        let message = await before.repository.subscribe(try Self.messagePicture(), for: MediaConsumer())
        await before.time.settle()
        await before.repository.release(message)
        await before.stop()

        // Act
        let after = try PictureRig.make(root: root)
        let relaunched = try #require(await MediaSourceBuilding.built(in: after.time.activity) { RepositoryRoomAvatars(repository: after.repository) })
        _ = relaunched.subscribe(Self.person, pixels: 72) { _ in }
        _ = await after.repository.subscribe(try Self.messagePicture(), for: MediaConsumer())
        await after.time.settle()

        // Assert
        #expect(after.transfers.paths.isEmpty, "after a relaunch: \(after.transfers.paths)")
    }

    /// A message picture's request as a timeline row makes it: the server thumbnail of a 640-pixel box.
    static func messagePicture() throws -> MediaRequest {
        let target = try TargetPixels(640)
        return MediaRequest(
            key: try MediaResourceKey(source: .plain(picture), variant: .serverThumbnail(ThumbnailBucket.fitting(target, role: .content), .still)),
            role: .content, target: .image(target), priority: .visible, demand: .automatic)
    }
}

/// A media repository over a scratch cache and a recording server that answers every download and thumbnail with a
/// PNG of the asked width.
@MainActor
struct PictureRig {
    /// The clocks the repository runs on.
    let time: ManualTimeSource
    /// The server.
    let transfers: RecordingPictureServer
    /// The repository.
    let repository: MediaRepository
    /// Its loop.
    let loop: Task<Void, Never>

    /// A rig whose cache lives under `root` (a new folder unless a relaunch names the earlier one).
    static func make(root given: URL? = nil) throws -> PictureRig {
        let root = try given ?? TestScratch.newFolder(named: "picture-keeping")
        let caches = root.appending(path: "cache", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: caches, withIntermediateDirectories: true)
        let time = ManualTimeSource()
        let transfers = RecordingPictureServer()
        let repository = MediaRepository(
            MediaDependencies(
                scope: .account(GalleryIDs.account), homeserver: try ServerName("example.org"), generation: .authenticated, transfers: transfers,
                cache: DiskMediaCache(directory: caches.appending(path: "media", directoryHint: .isDirectory)),
                decoded: DecodedImageCache(caps: DecodedCacheCaps(content: 64 << 20, avatars: 32 << 20)), gate: DecodeGate(), outgoing: NoStagedUploads(),
                temporary: TemporaryPlaintextArea(root: root.appending(path: "tmp", directoryHint: .isDirectory), processID: 1), time: time.timeSource))
        let loop = time.activity.root("media.repository") { await repository.run(memoryPressure: MemoryPressureFeed.none()) }
        return PictureRig(time: time, transfers: transfers, repository: repository, loop: loop)
    }

    /// Stops the repository's loop, as a quit does.
    func stop() async {
        loop.cancel()
        await loop.value
    }
}

/// A server that answers every download with a PNG, records each path, and keeps one ordered log of its answers and of
/// what the test notes (a picture handed to a view).
final class RecordingPictureServer: TransferSender, Sendable {
    /// The paths asked, in order, and the log.
    private let state = Mutex<(paths: [String], log: [String])>(([], []))

    /// A server with nothing asked.
    init() {}

    /// The paths asked, in order.
    var paths: [String] {
        state.withLock { $0.paths }
    }

    /// The answers (`answer <path>`) and the notes, in order.
    var log: [String] {
        state.withLock { $0.log }
    }

    /// Adds `event` to the log.
    func note(_ event: String) {
        state.withLock { $0.log.append(event) }
    }

    /// Uploads are not part of these tests.
    func upload(_ request: UploadRequest, progress: TransferID) async throws(NetworkFailure) -> UploadReceipt {
        throw .localFault(.unclassifiedTransportOutcome)
    }

    /// Records the path and answers a one-pixel PNG.
    func download(_ request: DownloadRequest, into target: DownloadTarget, progress: TransferID) async throws(NetworkFailure) -> DownloadReceipt {
        let path = request.download.path.encoded
        state.withLock { $0.paths.append(path) }
        let png = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==") ?? Data()
        do {
            try png.write(to: target.destination, options: .atomic)
        } catch {
            throw .localFault(.unclassifiedTransportOutcome)
        }
        state.withLock { $0.log.append("answer " + path) }
        return DownloadReceipt(file: target.destination, byteCount: UInt64(png.count), contentType: "image/png", serverDate: .unknown(.notReportedByServer))
    }
}
