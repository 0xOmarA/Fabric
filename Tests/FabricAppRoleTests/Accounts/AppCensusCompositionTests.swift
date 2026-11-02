import FabricAPI
import FabricAccount
import FabricAppRole
import FabricCore
import FabricMedia
import FabricRuntime
import FabricStore
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing

/// The app's composition root counts in one census, `AppSystem.census` (backbone 6.4, CR-W13-70): `AppProcess` gives it
/// to the request coordinator and to `RuntimeEnvironment.resources`, and an account's surface builds its change feed,
/// the feed every window model subscribes to, over it, and its media: the account's disk cache, the process's decoded
/// images, the repository's decryptions and each preparer's staging.
@MainActor
@Suite(.scratchDirectory)
struct AppCensusCompositionTests {
    /// The opened process's environment and an opened surface's feed count in the system's census, where the
    /// coordinator's counters, the lease census and the surface's reader connections show; no lease is held before the
    /// runtime runs.
    @Test func processAndSurfaceCountInTheSystemCensus() async throws {
        // Arrange
        let scene = try AppScene()
        let account = try await scene.signIn()
        let process = try await AppProcess.open(scene.system)
        let row = try #require(await process.ownableAccounts().first { $0.key == account.key })

        // Act
        let opening = await AccountSurface.open(row, process: process)
        let snapshot = scene.system.census.snapshot()

        // Assert
        guard case .opened(let surface) = opening else {
            Issue.record("the surface did not open: \(opening)")
            return
        }
        #expect(process.environment.resources === scene.system.census)
        #expect(surface.feed.census === scene.system.census)
        #expect(Set(snapshot.counts.keys).isSuperset(of: Self.coordinatorAndLeases.map(CensusMeasure.live)))
        #expect(snapshot[.live(CensusName("sqlite.connections"))] == RuntimeRole.app.readerCount.value)
        #expect(snapshot[.live(CensusName("leases.tracked"))] == 0)
    }

    /// An opened surface's caches count in the system's census from the moment they are built: the account's disk cache
    /// (`cache.media.entries`) and the process's decoded images (`cache.decodedImages.entries` and `.bytes`), each at
    /// zero before anything is shown. A cache built over another census leaves its measure out of this one.
    @Test func openedSurfaceCountsItsMediaCachesInTheSystemCensus() async throws {
        // Arrange
        let scene = try AppScene()
        let account = try await scene.signIn()

        // Act
        let opened = try await OpenedSurface.open(account, in: scene)
        let snapshot = scene.system.census.snapshot()

        // Assert
        #expect(snapshot.counts[.live(CensusName("cache.media.entries"))] == 0)
        #expect(snapshot.counts[.live(CensusName("cache.decodedImages.entries"))] == 0)
        #expect(snapshot.counts[.heldBytes(CensusName("cache.decodedImages.bytes"))] == 0)
        withExtendedLifetime(opened) {}
    }

    /// A preparer the surface hands out stages a 1,000-byte file through the cipher in the system's census: the chunk read
    /// and its ciphertext peak at 2,000 bytes there, and once the plan is returned no chunk is held and the staging file is
    /// closed.
    @Test func surfacePreparerStagesAFileInTheSystemCensus() async throws {
        // Arrange
        let scene = try AppScene()
        let opened = try await OpenedSurface.open(try await scene.signIn(), in: scene)
        let file = try Self.document(bytes: Self.fileBytes)
        let preparer = await opened.surface.media.preparer()
        let before = scene.system.census.snapshot()

        // Act
        _ = try await preparer.prepare(file, name: "notes.txt")
        let after = scene.system.census.snapshot()

        // Assert
        #expect(after.peak(of: Self.chunks) == 2 * Self.fileBytes)
        #expect(after[.heldBytes(Self.chunks)] == 0)
        #expect(after[Self.openFiles] == before[Self.openFiles])
    }

    /// The surface's repository opens a cached encrypted attachment of 1,000 bytes by decrypting it in the system's
    /// census: the ciphertext chunk and its plaintext peak at 2,000 bytes there, and once the plaintext is closed no chunk
    /// is held and the decryption's file is closed.
    @Test func surfaceRepositoryDecryptsAnAttachmentInTheSystemCensus() async throws {
        // Arrange
        let scene = try AppScene()
        let opened = try await OpenedSurface.open(try await scene.signIn(), in: scene)
        let cached = try await Self.cachedAttachment(of: try Self.document(bytes: Self.fileBytes))
        let before = scene.system.census.snapshot()

        // Act
        let plaintext = try await opened.surface.media.repository.open(cached)
        plaintext.close()
        let after = scene.system.census.snapshot()

        // Assert
        #expect(after.peak(of: Self.chunks) == 2 * Self.fileBytes)
        #expect(after[.heldBytes(Self.chunks)] == 0)
        #expect(after[Self.openFiles] == before[Self.openFiles])
    }

    /// The size of the file the media tests stage or decrypt: one chunk, so the cipher's peak is the chunk and the one it
    /// made of it.
    private static let fileBytes = 1_000
    /// The cipher's meter.
    private static let chunks = CensusName("crypto.attachmentChunks")
    /// Open files.
    private static let openFiles = CensusMeasure.live(CensusName("files.open"))

    /// A text file of `bytes` bytes in a fresh scratch folder.
    private static func document(bytes: Int) throws -> URL {
        let file = try TestScratch.newFolder(named: "census-media").appending(path: "notes.txt")
        try Data(repeating: UInt8(ascii: "n"), count: bytes).write(to: file)
        return file
    }

    /// `file` encrypted as an attachment and cached as its ciphertext, staged by a preparer of its own (counting in a
    /// census nobody reads), so only the decryption under test counts in the system's census.
    private static func cachedAttachment(of file: URL) async throws -> CachedMedia {
        let folder = try TestScratch.newFolder(named: "census-ciphertext")
        let preparer = MediaPreparer(
            staging: AccountFolder(["staging"], in: folder), temporary: TemporaryPlaintextArea(root: folder.appending(path: "tmp"), processID: 9),
            mediaConfig: .unknown(.notYetLoaded))
        let staged = try await preparer.prepare(file, name: "notes.txt").content
        let reference = EncryptedFileRef(uri: try MxcUri("mxc://fabric.test/census"), encryption: staged.encryption)
        return CachedMedia(
            key: try MediaResourceKey(source: .encrypted(reference), variant: .original),
            file: CachedFile(url: staged.file.url, bytes: Int64(staged.file.byteCount), content: .ciphertext))
    }

    /// The counters the coordinator and the lease census make when they are built.
    static let coordinatorAndLeases = [
        CensusName("net.inFlight"), CensusName("net.singleFlight"), CensusName("net.negativeCache"), CensusName("net.admissionWaiters"),
        CensusName("net.deadlineWatches"), CensusName("timers.clockSleepers"), CensusName("leases.tracked"),
    ]
}

/// An app process over a scene's system and the opened surface of one of its accounts.
@MainActor
private struct OpenedSurface {
    /// The process, kept for as long as the surface is used.
    let process: AppProcess
    /// The account's surface.
    let surface: AccountSurface

    /// Opens the process of `scene` and the surface of `account`; fails when the surface does not open.
    static func open(_ account: RegisteredAccount, in scene: AppScene) async throws -> OpenedSurface {
        let process = try await AppProcess.open(scene.system)
        let row = try #require(await process.ownableAccounts().first { $0.key == account.key })
        let opening = await AccountSurface.open(row, process: process)
        guard case .opened(let surface) = opening else {
            throw SurfaceFailure.notOpened
        }
        return OpenedSurface(process: process, surface: surface)
    }
}

/// Why a test's surface is missing.
private enum SurfaceFailure: Error {
    /// `AccountSurface.open` found the store unavailable.
    case notOpened
}
