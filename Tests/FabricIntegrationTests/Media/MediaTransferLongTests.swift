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
/// Measured in a `FootprintChild`, which runs nothing but the transfer, in the system allocator's space-efficient
/// mode (`MallocSpaceEfficient=1`, set by `scripts/test.sh long` on the `swift test` process the child inherits its
/// environment from; CR-W13-13). ES-B15 limits what the transfer pipeline holds (MEM-05). In the allocator's default
/// mode the footprint also carries the buffers the pipeline already freed for as long as the allocator keeps them
/// (PN F-PN33): CFNetwork's upload buffers and Network.framework's 4 MiB receive deliveries left 56 to 64 MB of freed
/// regions in the zones while at most 5.9 MiB was in use, and whether those pages went back decided the reading, so
/// the same transfer grew by 15 to 70 MiB. In the space-efficient mode it grows by 0.9 to 4.3 MiB. The test's own
/// buffers stay out of the window: the source is written with one reused block before the baseline, and the
/// downloaded file is hashed after the peak is taken.
struct MediaTransferLongTests {
    /// The largest footprint growth allowed (ES-B15).
    static let footprintBudget: UInt64 = 64 << 20

    /// The file round-trips byte for byte (its SHA-256 equals the source's) while the physical footprint of the
    /// child process that runs it, sampled every half second, never grows by 64 MB or more over its value before
    /// the transfer (MEM-05: every stage streams in chunks), read in the allocator's space-efficient mode. The child
    /// starts its own server, so the test takes no slot of this process's pool.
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
        #expect(
            measurement.allocator == .spaceEfficient,
            "ES-B15 is measured with MallocSpaceEfficient=1 in the launch environment; run it through scripts/test.sh long")
        #expect(result == .hashed(source))
        #expect(
            measurement.peak < measurement.baseline + Self.footprintBudget,
            "the footprint grew by \(measurement.growth) bytes over a baseline of \(measurement.baseline)")
    }
}

/// The 4 GB round trip, run in a `FootprintChild`: it prepares the file, uploads it to tuwunel, downloads it from
/// FixtureHTTP through the media repository and opens the decrypted file, and measures all of that with a
/// `FootprintSampler`; it hashes the decrypted file after the peak is taken.
enum MediaTransferWorkload {
    /// The server name of the child's tuwunel: the child builds its own template database, and a name of its own
    /// keeps that template apart from the parent's under the run folder both processes share.
    static let serverName = "transfer.test"
    /// The size of the transferred file.
    static let transferBytes = 4_000_000_000
    /// The write and hash chunk, outside the measured window.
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
                return try await downloaded(key, with: repository, servedAt: served)
            })
            let result = try peak.result.hashed()
            await server.stop()
            return FootprintMeasurement(
                baseline: baseline, peak: peak.footprint, outcome: .transferred(source: sourceHash, result: result))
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

    /// Downloads `key` through the repository, deletes the served copy and opens the decrypted file, or returns the
    /// state that ended the download.
    private static func downloaded(_ key: MediaResourceKey, with repository: MediaRepository, servedAt served: URL) async throws
        -> DownloadedFile
    {
        let state = try await download(key, with: repository)
        try? FileManager.default.removeItem(at: served)
        guard case .ready(.file(let cached)) = state else {
            return .notDownloaded(String(describing: state))
        }
        return .opened(try await repository.open(cached))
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
        var block = Data((0..<chunk).map { UInt8(truncatingIfNeeded: $0 &* 31) })
        var digest = SHA256()
        for index in 0..<(transferBytes / chunk) {
            for byte in 0..<8 {
                block[byte] = UInt8(truncatingIfNeeded: index >> (byte * 8))
            }
            digest.update(data: block)
            try handle.write(contentsOf: block)
        }
        return Data(digest.finalize())
    }

    /// The SHA-256 of the file at `url`, read in chunks.
    fileprivate static func hash(of url: URL) throws -> Data {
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

/// What the measured window of the round trip left: the decrypted file, still open, or why there is none.
private enum DownloadedFile: Sendable {
    /// The repository opened the downloaded resource as this plaintext.
    case opened(Plaintext)
    /// The download ended without a file, in this state.
    case notDownloaded(String)

    /// Hashes the decrypted file and closes it, which deletes it: done after the peak is taken, so the test's own
    /// reads stay out of the footprint the pipeline is measured by.
    func hashed() throws -> TransferResult {
        switch self {
        case .notDownloaded(let state):
            return .notDownloaded(state)
        case .opened(let plaintext):
            defer { plaintext.close() }
            guard case .temporary(let file) = plaintext else {
                return .notDownloaded(String(describing: plaintext))
            }
            return .hashed(try MediaTransferWorkload.hash(of: file.url))
        }
    }
}

/// What the round trip produced.
enum TransferResult: Codable, Equatable, Sendable {
    /// The SHA-256 of the decrypted file.
    case hashed(Data)
    /// The download ended without a file, in this state.
    case notDownloaded(String)
}
