import FabricAPI
import FabricCore
import FabricCrypto
import FabricE2EE
import FabricJSON
import FabricProtocol
import FabricStore
import FabricTestScratchTesting
import FabricTestTime
import FabricWork
import Foundation
import Testing

/// A history bundle whose download is refused (EI 1.30; the audit's C-6): only media that is gone (404 `M_NOT_FOUND`)
/// marks the bundle expired; any other refusal fails the chunk, the bundle stays `importing`, and the drain tries again
/// after its pause. Before, every refusal marked the bundle expired for good, so a forbidden or throttled media server
/// lost the room's history.
@Suite(.scratchDirectory)
struct BundleDownloadRefusalTests {
    /// The bundle's room.
    static let room = try! RoomId("!history:fabric.test")
    /// The inviter.
    static let inviter = try! UserId("@alice:fabric.test")

    /// The media server refuses the download as forbidden: the chunk fails, and the bundle is still `importing`, to be
    /// downloaded again.
    @Test func aForbiddenDownloadIsTriedAgain() async throws {
        // Arrange
        let store = try await Self.importingBundle()
        let job = Self.job(on: store, media: RefusingMedia(failure: .rejected(.forbidden, status: 403)))

        // Act
        let failed = try await Self.runChunk(job, on: store)
        let state = try await Self.state(on: store)

        // Assert
        #expect(failed)
        #expect(state == .importing)
    }

    /// The media server no longer has the file: the bundle is marked expired, as before.
    @Test func aMissingFileExpiresTheBundle() async throws {
        // Arrange
        let store = try await Self.importingBundle()
        let job = Self.job(on: store, media: RefusingMedia(failure: .rejected(.notFound, status: 404)))

        // Act
        let failed = try await Self.runChunk(job, on: store)
        let state = try await Self.state(on: store)

        // Assert
        #expect(!failed)
        #expect(state == .expired)
    }

    /// A unit store with one bundle from the inviter, accepted for import.
    static func importingBundle() async throws -> CoreUnitStore {
        let store = try await CoreUnitStore.make()
        var encryptor = try AttachmentEncryptor()
        _ = try encryptor.encrypt(Array(#"{"room_keys":[]}"#.utf8))
        let file = EncryptedFileCoding.file(for: encryptor.finish(), at: try MxcUri("mxc://fabric.test/bundle")).jsonValue().encoded()
        try await store.write { txn throws(StoreFailure) in
            let room = try txn.intern(Self.room)
            let inviter = try txn.intern(Self.inviter)
            try PendingBundleStore.store(room: room, inviter: inviter, file: file, receivedAt: ServerInstant(milliseconds: 1_000), in: &txn)
            try PendingBundleStore.setState(.importing, room: room, inviter: inviter, in: &txn)
        }
        return store
    }

    /// The import job of `store`, downloading through `media`.
    static func job(on store: CoreUnitStore, media: any BundleMedia) -> ImportBundleJob {
        let creator = IntentCreator(kinds: store.kinds)
        return ImportBundleJob(
            device: store.own, media: media, decryption: DecryptionService(device: store.own, creator: creator, sources: .detached),
            facts: FixedEncryption(fact: AttributionUnit.encrypted), creator: creator, clock: ObservedHomeserverClock(time: ManualTimeSource().timeSource))
    }

    /// Runs one chunk as `JobBox` does; returns whether its compute failed (the drain then pauses and tries again).
    static func runChunk(_ job: ImportBundleJob, on store: CoreUnitStore) async throws -> Bool {
        let planning = try await store.read { snapshot throws(StoreFailure) in try job.prepareChunk(snapshot) }
        guard case .chunk(let work) = planning else {
            throw BundleRefusalTestError.nothingToRun
        }
        let output: BundleImportOutput
        do {
            output = try await job.compute(work)
        } catch {
            return true
        }
        _ = try await store.write { txn throws(StoreFailure) in try job.commit(output, in: &txn) }
        return false
    }

    /// The bundle's state now.
    static func state(on store: CoreUnitStore) async throws -> BundleState? {
        try await store.read { snapshot throws(StoreFailure) in
            guard case .interned(let room) = try snapshot.lookup(Self.room), case .interned(let inviter) = try snapshot.lookup(Self.inviter) else {
                return nil
            }
            return try PendingBundleStore.bundle(room: room, inviter: inviter, in: snapshot)?.state
        }
    }
}

/// Bundle media whose every download fails with `failure`.
private struct RefusingMedia: BundleMedia {
    /// The failure.
    let failure: NetworkFailure

    /// Fails.
    func ciphertext(of uri: MxcUri, trace: TraceID) async throws(NetworkFailure) -> [UInt8] {
        throw failure
    }
}

/// Why a refusal test could not run.
private enum BundleRefusalTestError: Error {
    /// The job had no chunk to run.
    case nothingToRun
}
