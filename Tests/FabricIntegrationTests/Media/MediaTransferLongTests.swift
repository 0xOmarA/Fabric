import CryptoKit
import FabricAPI
import FabricCore
import FabricMedia
import FabricNet
import FabricTestDoubles
import FabricTestHarness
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
struct MediaTransferLongTests {
    /// The size of the transferred file.
    static let transferBytes = 4_000_000_000
    /// The write and hash chunk.
    static let chunk = 8_000_000
    /// The largest footprint growth allowed (ES-B15).
    static let footprintBudget: UInt64 = 64 << 20

    /// The file round-trips byte for byte (its SHA-256 equals the source's) while the test process's
    /// physical footprint, sampled every half second, never grows by 64 MB or more over its value before the
    /// transfer (MEM-05: every stage streams in chunks).
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(60)))
    func encryptedFourGigabyteFileRoundTripsWithinFootprintLong() async throws {
        let instance = try await TuwunelInstance.start(
            InstanceVariant(suite: "media-4g", media: .uploadLimit(bytes: Self.transferBytes + (64 << 20))))
        let scratch = FileManager.default.temporaryDirectory.appending(path: "fabric-4g-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }
        let site = scratch.appending(path: "site", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: site, withIntermediateDirectories: true)
        let server = try await FixtureHTTP.serve(site)
        do {
            // Arrange
            let alice = try await instance.registerUser(prefix: "alice")
            let account = try AccountKey("00112233445566778899aabbccddeeff")
            let uploads = try Self.coordinator(account, homeserver: instance.baseURL.absoluteString, token: alice.accessToken)
            let downloads = try Self.coordinator(account, homeserver: "http://127.0.0.1:\(server.port)", token: alice.accessToken)
            let area = TemporaryPlaintextArea(root: scratch.appending(path: "tmp"), processID: 1)
            let repository = MediaRepository(
                MediaDependencies(
                    scope: .account(account), homeserver: try ServerName(instance.serverName), generation: .authenticated,
                    transfers: downloads, cache: DiskMediaCache(directory: scratch.appending(path: "Caches/media")),
                    decoded: DecodedImageCache(), gate: DecodeGate(), outgoing: NothingStaged(), temporary: area, time: .system))
            let source = scratch.appending(path: "source.bin")
            let sourceHash = try Self.writeSource(to: source)
            let preparer = MediaPreparer(staging: scratch.appending(path: "staging"), temporary: area, mediaConfig: .unknown(.notYetLoaded))
            let probe = FootprintSampler()
            let baseline = try probe.physicalFootprint()

            // Act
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
                return try await Self.downloadedHash(of: key, with: repository, servedAt: served)
            })
            await server.stop()

            // Assert
            #expect(peak.result == .hashed(sourceHash))
            #expect(peak.footprint < baseline + Self.footprintBudget)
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
enum TransferResult: Equatable, Sendable {
    /// The SHA-256 of the decrypted file.
    case hashed(Data)
    /// The download ended without a file, in this state.
    case notDownloaded(String)
}

/// The largest footprint seen while some work ran, and the work's result.
struct FootprintPeak<Value: Sendable>: Sendable {
    /// What the work returned.
    let result: Value
    /// The largest physical footprint sampled, in bytes.
    let footprint: UInt64
}

/// Reads this test process's physical footprint with `/usr/bin/footprint` (the in-process route needs
/// `unsafe`, which lint L2 confines to the island files), and samples it while work runs.
struct FootprintSampler: Sendable {
    /// The interval between samples.
    static let interval = Duration.milliseconds(500)

    /// Runs `work` and samples the footprint until it returns.
    func peak<Value: Sendable>(during work: @escaping @Sendable () async throws -> Value) async throws -> FootprintPeak<Value> {
        try await withThrowingTaskGroup(of: FootprintSample<Value>.self) { group in
            group.addTask { .finished(try await work()) }
            group.addTask {
                var largest: UInt64 = 0
                while !Task.isCancelled {
                    largest = max(largest, (try? physicalFootprint()) ?? 0)
                    try? await Task.sleep(for: Self.interval)
                }
                return .sampled(largest)
            }
            guard case .finished(let value) = try await group.next() else {
                throw FootprintFailure.workDidNotFinish
            }
            group.cancelAll()
            guard case .sampled(let largest) = try await group.next() else {
                throw FootprintFailure.workDidNotFinish
            }
            return FootprintPeak(result: value, footprint: max(largest, try physicalFootprint()))
        }
    }

    /// The current physical footprint of this process in bytes.
    func physicalFootprint() throws -> UInt64 {
        let report = FileManager.default.temporaryDirectory.appending(path: "fabric-footprint-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: report) }
        let process = Process()
        process.executableURL = URL(filePath: "/usr/bin/footprint")
        process.arguments = ["--pid", String(ProcessInfo.processInfo.processIdentifier), "--noCategories", "--json", report.path(percentEncoded: false)]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        let document = try JSONSerialization.jsonObject(with: Data(contentsOf: report)) as? [String: Any]
        let processes = document?["processes"] as? [[String: Any]] ?? []
        let entry = processes.first { ($0["pid"] as? Int).map(Int32.init) == ProcessInfo.processInfo.processIdentifier }
        guard let footprint = ((entry?["auxiliary"] as? [String: Any])?["phys_footprint"] as? NSNumber)?.uint64Value, footprint > 0 else {
            throw FootprintFailure.unreadableReport
        }
        return footprint
    }
}

/// One finished child of the sampler's group.
private enum FootprintSample<Value: Sendable>: Sendable {
    /// The work returned.
    case finished(Value)
    /// The sampler stopped with this peak.
    case sampled(UInt64)
}

/// Why the footprint could not be measured.
enum FootprintFailure: Error {
    /// The report did not name this process's footprint.
    case unreadableReport
    /// The sampler ended before the work.
    case workDidNotFinish
}
