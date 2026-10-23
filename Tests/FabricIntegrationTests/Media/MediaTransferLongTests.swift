import CryptoKit
import Darwin
import FabricAPI
import FabricCore
import FabricMedia
import FabricNet
import FabricTestDoubles
import FabricTestHarness
import FabricTestScratch
import Foundation
import Testing

/// ES-B15 (`media.transfer4G`, long suite): a 4 GB encrypted file prepared, uploaded to tuwunel and downloaded
/// through the real coordinator and the media repository, never through the fault proxy (it buffers bodies in
/// memory).
///
/// tuwunel holds a whole media file in memory and drops the connection when it serves one above 2 GiB on
/// macOS (measured: 2,000,000,000 bytes download, 2,200,000,000 bytes end in a connection loss, while
/// Fabric's coordinator downloads 2,200,000,000 bytes from a plain HTTP server), so the download half reads
/// the same ciphertext from FixtureHTTP at the authenticated download path: a weaker oracle for that half
/// (an HTTP server, not a Matrix server; ES 4.2), still independent of Fabric. Every copy is deleted as soon
/// as the next stage holds the bytes, so the disk peak is about 8 GB.
///
/// Measured in a `FootprintChild`: the other long suites of the target (`KeyImportFootprintLongTests`) share this
/// process, and the key import's setup once added about 9.5 MiB to the transfer's growth (67.06 MiB, while the
/// transfer alone grows by 57 to 59 MiB).
struct MediaTransferLongTests {
    /// The largest footprint growth allowed (ES-B15).
    static let footprintBudget: UInt64 = 64 << 20

    /// The file round-trips byte for byte (its SHA-256 equals the source's) while the physical footprint of the
    /// child process that runs it, sampled every half second, never grows by 64 MB or more over its value before
    /// the transfer (MEM-05: every stage streams in chunks). The child starts its own server, so the test takes no
    /// slot of this process's pool.
    @Test(.timeLimit(.minutes(60)))
    func encryptedFourGigabyteFileRoundTripsWithinFootprintLong() async throws {
        // Arrange
        let workload = FootprintWorkload.mediaTransfer4G

        // Act
        let report = try await FootprintChild.measure(workload)

        // Assert
        guard case .measured(let measurement) = report else {
            Issue.record("the transfer child measured nothing: \(report)")
            return
        }
        guard case .transferred(let source, let result) = measurement.outcome else {
            Issue.record("the transfer child reported \(measurement.outcome)")
            return
        }
        #expect(measurement.process != getpid())
        #expect(result == .hashed(source))
        #expect(
            measurement.peak < measurement.baseline + Self.footprintBudget,
            "the footprint grew by \(measurement.growth) bytes over a baseline of \(measurement.baseline)")
    }
}

/// The 4 GB round trip, run in a `FootprintChild`: it prepares the file, uploads it to tuwunel, downloads it from
/// FixtureHTTP through the media repository, and measures all of that with a `FootprintSampler`.
enum MediaTransferWorkload {
    /// The server name of the child's tuwunel: the child builds its own template database, and a name of its own
    /// keeps that template apart from the parent's under the run folder both processes share.
    static let serverName = "transfer.test"
    /// The size of the transferred file.
    static let transferBytes = 4_000_000_000
    /// The write and hash chunk.
    static let chunk = 8_000_000

    /// Runs the round trip and returns its footprint with the source's hash and what the download produced.
    static func run() async throws -> FootprintMeasurement {
        try await withScratchDirectory(named: "media-4g") { scratch in
            try await roundTrip(in: scratch)
        }
    }

    /// The round trip with every file in `scratch`.
    private static func roundTrip(in scratch: URL) async throws -> FootprintMeasurement {
        let instance = try await TuwunelInstance.start(
            InstanceVariant(suite: "media-4g", serverName: serverName, media: .uploadLimit(bytes: transferBytes + (64 << 20))))
        let site = scratch.appending(path: "site", directoryHint: .isDirectory)
        let server: FixtureHTTP
        do {
            try FileManager.default.createDirectory(at: site, withIntermediateDirectories: true)
            server = try await FixtureHTTP.serve(site)
        } catch {
            await instance.stop(retaining: .keep)
            throw error
        }
        do {
            let alice = try await instance.registerUser(prefix: "alice")
            let account = try AccountKey("00112233445566778899aabbccddeeff")
            let uploads = try coordinator(account, homeserver: instance.baseURL.absoluteString, token: alice.accessToken)
            let downloads = try coordinator(account, homeserver: "http://127.0.0.1:\(server.port)", token: alice.accessToken)
            let area = TemporaryPlaintextArea(root: scratch.appending(path: "tmp"), processID: 1)
            let repository = MediaRepository(
                MediaDependencies(
                    scope: .account(account), homeserver: try ServerName(instance.serverName), generation: .authenticated,
                    transfers: downloads, cache: DiskMediaCache(directory: scratch.appending(path: "Caches/media")),
                    decoded: DecodedImageCache(), gate: DecodeGate(), outgoing: NothingStaged(), temporary: area, time: .system))
            let source = scratch.appending(path: "source.bin")
            let sourceHash = try writeSource(to: source)
            let preparer = MediaPreparer(staging: scratch.appending(path: "staging"), temporary: area, mediaConfig: .unknown(.notYetLoaded))
            let probe = FootprintSampler()
            let baseline = try probe.physicalFootprint()
            let peak = try await probe.peak(during: {
                let plan = try await preparer.prepare(source, name: "big.bin")
                try FileManager.default.removeItem(at: source)
                let receipt = try await uploads.upload(
                    UploadRequest(
                        scope: .account(account),
                        operation: .direct(MediaLocator(generation: .authenticated).uploadDirect(plan.content.file, .named("big.bin"))),
                        options: SendOptions(priority: .userInitiated, trace: .random())),
                    progress: TransferID(owner: "long", part: .original))
                await instance.stop()
                let served = site.appending(path: "_matrix/client/v1/media/download/\(receipt.uri.server.rawValue)/\(receipt.uri.mediaId)")
                try FileManager.default.createDirectory(at: served.deletingLastPathComponent(), withIntermediateDirectories: true)
                try FileManager.default.moveItem(at: plan.content.file.url, to: served)
                let key = try MediaResourceKey(
                    source: .encrypted(EncryptedFileRef(uri: receipt.uri, encryption: plan.content.encryption)), variant: .original)
                return try await downloadedHash(of: key, with: repository, servedAt: served)
            })
            await server.stop()
            return FootprintMeasurement(
                baseline: baseline, peak: peak.footprint, outcome: .transferred(source: sourceHash, result: peak.result))
        } catch {
            await server.stop()
            await instance.stop(retaining: .keep)
            throw error
        }
    }

    /// A coordinator for `account` at `homeserver` with a fixed token, on the system clocks.
    private static func coordinator(_ account: AccountKey, homeserver: String, token: String) throws -> RequestCoordinator {
        RequestCoordinator(
            configuration: CoordinatorConfiguration(
                accounts: SingleAccount(account: account, homeserver: try HomeserverURL(validating: homeserver)),
                credentials: StaticToken(token: AccessToken(token)), transport: URLSessionTransport(appVersion: "test"), time: .system,
                spill: .memoryOnly))
    }

    /// Downloads `key` through the repository, deletes the served copy, opens the decrypted file and returns
    /// its SHA-256, or the state that ended the download.
    private static func downloadedHash(of key: MediaResourceKey, with repository: MediaRepository, servedAt served: URL) async throws
        -> TransferResult
    {
        let state = try await download(key, with: repository)
        try? FileManager.default.removeItem(at: served)
        guard case .ready(.file(let cached)) = state else {
            return .notDownloaded(String(describing: state))
        }
        let plaintext = try await repository.open(cached)
        defer { plaintext.close() }
        guard case .temporary(let file) = plaintext else {
            return .notDownloaded(String(describing: plaintext))
        }
        return .hashed(try hash(of: file.url))
    }

    /// Downloads `key` through the repository's loop and returns the first ready or failed state.
    private static func download(_ key: MediaResourceKey, with repository: MediaRepository) async throws -> MediaFetchState {
        try await withThrowingTaskGroup(of: MediaFetchState?.self) { group in
            group.addTask {
                await repository.run(memoryPressure: AsyncStream { $0.finish() })
                return nil
            }
            group.addTask {
                let subscription = await repository.subscribe(
                    MediaRequest(key: key, role: .content, target: .file, priority: .userInitiated, demand: .automatic), for: MediaConsumer())
                for await state in subscription.states where mediaIsReady(state) || mediaFailed(state) {
                    return state
                }
                return .idle
            }
            let first = try await group.next() ?? .idle
            group.cancelAll()
            return first ?? .idle
        }
    }

    /// Writes the source file in chunks of a pattern whose first eight bytes number the chunk, and returns
    /// its SHA-256.
    private static func writeSource(to url: URL) throws -> Data {
        FileManager.default.createFile(atPath: url.path(percentEncoded: false), contents: nil)
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        let pattern = Data((0..<chunk).map { UInt8(truncatingIfNeeded: $0 &* 31) })
        var digest = SHA256()
        for index in 0..<(transferBytes / chunk) {
            let block = Data((0..<8).map { UInt8(truncatingIfNeeded: index >> ($0 * 8)) }) + pattern.dropFirst(8)
            digest.update(data: block)
            try handle.write(contentsOf: block)
        }
        return Data(digest.finalize())
    }

    /// The SHA-256 of the file at `url`, read in chunks.
    private static func hash(of url: URL) throws -> Data {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var digest = SHA256()
        while try autoreleasepool(invoking: { () throws -> Bool in
            guard let block = try handle.read(upToCount: chunk), !block.isEmpty else {
                return false
            }
            digest.update(data: block)
            return true
        }) {}
        return Data(digest.finalize())
    }
}

/// What the round trip produced.
enum TransferResult: Codable, Equatable, Sendable {
    /// The SHA-256 of the decrypted file.
    case hashed(Data)
    /// The download ended without a file, in this state.
    case notDownloaded(String)
}
