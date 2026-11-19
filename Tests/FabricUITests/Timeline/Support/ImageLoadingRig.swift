import AppKit
import FabricAPI
import FabricCore
import FabricCrypto
import FabricJSON
import FabricMedia
@testable import FabricPresentation
import FabricProtocol
import FabricTestScratch
import FabricTestTime
import FabricUI
import Foundation
import ImageIO
import Synchronization
import UniformTypeIdentifiers

/// The account's media repository as the timeline's image rows use it, over scripted downloads and a scratch cache, on a
/// manual clock: the repository's loop runs as a tracked root of the clock's activity until the rig is ended, so
/// `time.settle()` returns once every fetch, decode and read the rows set in motion reached its next wait.
///
/// Two rigs over one folder (`relaunched()`) are two launches of the app over the same cache: the second has a new
/// repository, a new decoded-image cache and a new clock, and only the files on disk in common.
@MainActor
final class ImageLoadingRig {
    /// The homeserver of the rig's media.
    static let server = "example.org"

    /// The scratch folder holding the cache and the temporary area.
    let root: URL
    /// The repository's clocks and the activity its work and the source's reads are counted in.
    let time: ManualTimeSource
    /// The scripted downloads.
    let transfers: ScriptedImageTransfers
    /// The disk cache.
    let cache: DiskMediaCache
    /// The repository.
    let repository: MediaRepository
    /// The repository's loop.
    private let loop: Task<Void, Never>

    /// A rig over a new scratch folder named `name`.
    convenience init(named name: String) throws {
        try self.init(root: TestScratch.newFolder(named: name), transfers: ScriptedImageTransfers())
    }

    /// A rig over `root`, downloading through `transfers`.
    private init(root: URL, transfers: ScriptedImageTransfers) throws {
        self.root = root
        self.transfers = transfers
        let time = ManualTimeSource()
        self.time = time
        transfers.pace(on: time.timeSource)
        let cacheFolder = root.appending(path: "cache", directoryHint: .isDirectory)
        if !FileManager.default.fileExists(atPath: cacheFolder.path(percentEncoded: false)) {
            try FileManager.default.createDirectory(at: cacheFolder, withIntermediateDirectories: false)
        }
        cache = DiskMediaCache(directory: cacheFolder.appending(path: "media", directoryHint: .isDirectory))
        let repository = MediaRepository(
            MediaDependencies(
                scope: .account(try AccountKey("00112233445566778899aabbccddeeff")), homeserver: try ServerName(Self.server),
                generation: .authenticated, transfers: transfers, cache: cache,
                decoded: DecodedImageCache(caps: DecodedCacheCaps(content: 64 << 20, avatars: 8 << 20)), gate: DecodeGate(),
                outgoing: NoStagedUploads(),
                temporary: TemporaryPlaintextArea(root: root.appending(path: "tmp", directoryHint: .isDirectory), processID: 1),
                time: time.timeSource))
        self.repository = repository
        loop = time.activity.root("media.repository") { await repository.run(memoryPressure: MemoryPressureFeed.none()) }
    }

    /// The same folder opened again by a new launch: a new repository, decoded cache and clock over the same files, with the
    /// same script of downloads.
    func relaunched() async throws -> ImageLoadingRig {
        try await end()
        return try ImageLoadingRig(root: root, transfers: transfers)
    }

    /// Stops the repository's loop and writes the cache's access order.
    func end() async throws {
        loop.cancel()
        await loop.value
        try? await cache.flushAccesses()
    }

    /// The timeline's image source over the repository, built inside a task of the rig's activity as the composition
    /// builds it, so its reads count there.
    func timelineSource(limit: AutomaticDownloadLimit = AutomaticDownloadLimit(), scale: CGFloat = 1) async -> RepositoryMediaInterest {
        let repository = repository
        let built = await MediaSourceBuilding.built(in: time.activity) { RepositoryMediaInterest(repository: repository, scale: scale, limit: limit) }
        guard let built else {
            preconditionFailure("the source is built")
        }
        return built
    }

    /// What `source` delivered for `media`'s tile, collected from now on.
    func show(_ media: MediaItem, in source: RepositoryMediaInterest) -> DeliveredImages {
        let delivered = DeliveredImages()
        delivered.token = source.subscribe(media, priority: .visible) { tile in delivered.tiles.append(tile) }
        return delivered
    }

    /// A JPEG of `width` × `height` pixels of seeded noise, so it weighs what a camera photo of that size does (about a
    /// byte per pixel at quality 0.8).
    static func photo(width: Int, height: Int, seed: UInt32 = 1) -> Data {
        encoded(bitmap(width: width, height: height, seed: seed), type: UTType.jpeg, quality: 0.8)
    }

    /// A picture of `width` × `height` pixels decoded from a 24-bit BMP built in memory: seeded noise, or (seed 0) a
    /// gradient by row that compresses to a few kilobytes.
    static func bitmap(width: Int, height: Int, seed: UInt32) -> CGImage? {
        let rowBytes = (width * 3 + 3) / 4 * 4
        func le(_ value: UInt32) -> [UInt8] { [UInt8(value & 0xFF), UInt8(value >> 8 & 0xFF), UInt8(value >> 16 & 0xFF), UInt8(value >> 24)] }
        var bytes: [UInt8] =
            Array("BM".utf8) + le(UInt32(54 + rowBytes * height)) + le(0) + le(54) + le(40) + le(UInt32(width)) + le(UInt32(height))
            + [1, 0, 24, 0] + le(0) + le(UInt32(rowBytes * height)) + le(2_835) + le(2_835) + le(0) + le(0)
        bytes.reserveCapacity(54 + rowBytes * height)
        var state = seed | 1
        for line in 0..<height {
            var row = [UInt8](repeating: 0, count: rowBytes)
            for index in 0..<(width * 3) {
                if seed == 0 {
                    row[index] = index % 3 == 2 ? UInt8(truncatingIfNeeded: line * 255 / max(height, 1)) : UInt8(index % 3 == 0 ? 180 : 100)
                } else {
                    state = state &* 1_664_525 &+ 1_013_904_223
                    row[index] = UInt8(truncatingIfNeeded: state >> 24)
                }
            }
            bytes += row
        }
        guard let source = CGImageSourceCreateWithData(Data(bytes) as CFData, nil) else {
            return nil
        }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }

    /// `image` encoded as `type`, at `quality` for a lossy type.
    static func encoded(_ image: CGImage?, type: UTType, quality: Double = 1) -> Data {
        guard let image else {
            return Data()
        }
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil) else {
            return Data()
        }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        CGImageDestinationFinalize(destination)
        return data as Data
    }

    /// A plain content URI of the rig's server.
    static func uri(_ mediaID: String) throws -> MxcUri {
        try MxcUri("mxc://\(server)/\(mediaID)")
    }

    /// The authenticated download path of `mediaID`.
    static func downloadPath(_ mediaID: String) -> String {
        "/_matrix/client/v1/media/download/\(server)/\(mediaID)"
    }

    /// The authenticated thumbnail path of `mediaID`, query left out.
    static func thumbnailPath(_ mediaID: String) -> String {
        "/_matrix/client/v1/media/thumbnail/\(server)/\(mediaID)"
    }

    /// A PNG of `width` × `height` pixels, a gradient so it compresses to a few kilobytes.
    static func png(width: Int, height: Int) -> Data {
        encoded(bitmap(width: width, height: height, seed: 0), type: UTType.png)
    }

    /// `plaintext` encrypted as an attachment, uploaded at `uri`.
    static func encrypted(_ plaintext: Data, at uri: MxcUri) throws -> EncryptedImage {
        var sink = MemoryAttachmentSink()
        let encryption = try AttachmentCipher.encrypt(source: ImageBytes(data: plaintext), into: &sink)
        let file = EncryptedFile(
            url: uri, key: EncryptedFileKey(k: encryption.key.revealJWKKeyText(), keyOperations: ["encrypt", "decrypt"], extractable: true),
            iv: encryption.ivBase64, hashes: EncryptedFileHashes(sha256: encryption.sha256Base64))
        return EncryptedImage(ciphertext: Data(sink.bytes), file: file)
    }

    /// An image row's media from Alice: `media` with `info`, named `name`.
    static func item(_ media: MediaMessage, name: String = "photo.png", event: String = "$photo:example.org") throws -> MediaItem {
        let header = EventHeader(
            event: try EventId(event), sender: try UserId("@alice:example.org"), senderLabel: .named(UserText("Alice")),
            authorship: .others, timestamp: ServerInstant(milliseconds: 1_700_000_000_000), time: "09:00", edit: .unedited, reactions: [],
            thread: .none, authenticity: .notEncrypted)
        var named = media
        named.filename = name
        return MediaItem(
            header: header, kind: .image, media: named, body: UserText(name), caption: nil, reply: .none, mentionsOfYou: .unmentioned)
    }

    /// The declared size of `width` × `height` pixels.
    static func size(_ width: Int, _ height: Int) throws -> DeclaredSize {
        .valid(try PixelSize(width: width, height: height))
    }
}

/// An encrypted upload: what the server holds and what the event carries.
struct EncryptedImage {
    /// The ciphertext the server serves.
    let ciphertext: Data
    /// The event's `file`.
    let file: EncryptedFile
}

/// Bytes in memory as an attachment's byte source.
struct ImageBytes: JSONByteSource {
    /// The bytes.
    let data: Data

    /// The count.
    var byteCount: Int { data.count }

    /// A range.
    func read(_ range: Range<Int>) throws(JSONByteSourceError) -> [UInt8] {
        Array(data[range])
    }
}

/// What a source delivered for one row's tile, in order.
@MainActor
final class DeliveredImages {
    /// Every tile state, in order.
    var tiles: [MediaTileState] = []
    /// The row's interest.
    var token: MediaInterestToken?

    /// The pictures among them, in order.
    var images: [CGImage] {
        tiles.compactMap { tile in
            if case .picture(let image) = tile { image } else { nil }
        }
    }

    /// The last state delivered.
    var last: MediaTileState? {
        tiles.last
    }
}

/// A `TransferSender` answering downloads from a script by path (query left out): bytes, or a classified failure; a path
/// with no script answers 404 `M_NOT_FOUND`, as a server without the file does.
final class ScriptedImageTransfers: TransferSender, Sendable {
    /// Answers by path and the requests seen.
    private let state = Mutex(ScriptedImageState())

    /// An empty script.
    init() {}

    /// Times `.after` answers on `time`'s continuous clock.
    func pace(on time: TimeSource) {
        let clock = OpenedClock.continuous(of: time)
        state.withLock { $0.clock = clock }
    }

    /// Answers every download of `path` with `answer` from now on.
    func answer(_ path: String, _ answer: ScriptedImageAnswer) {
        state.withLock { $0.answers[path] = answer }
    }

    /// The request paths seen, query left out, in order.
    var requests: [String] {
        state.withLock { $0.requests }
    }

    /// The bytes each answered request delivered, in request order (0 for a failure).
    var delivered: [Int] {
        state.withLock { $0.delivered }
    }

    /// Uploads are not part of these tests.
    func upload(_ request: UploadRequest, progress: TransferID) async throws(NetworkFailure) -> UploadReceipt {
        throw .localFault(.unclassifiedTransportOutcome)
    }

    /// Answers a download from the script.
    func download(_ request: DownloadRequest, into target: DownloadTarget, progress: TransferID) async throws(NetworkFailure)
        -> DownloadReceipt
    {
        let path = request.download.path.encoded
        let (answer, clock) = state.withLock { state -> (ScriptedImageAnswer, OpenedClock?) in
            state.requests.append(path)
            let answer = state.answers[path] ?? .failure(.rejected(.notFound, status: 404))
            switch answer {
            case .bytes(let data), .after(_, let data): state.delivered.append(data.count)
            case .failure: state.delivered.append(0)
            }
            return (answer, state.clock)
        }
        if case .after(let delay, _) = answer, let clock {
            do throws(CancellationError) {
                try await clock.sleep(for: delay)
            } catch {
                throw .localFault(.unclassifiedTransportOutcome)
            }
        }
        switch answer {
        case .bytes(let data), .after(_, let data):
            do {
                try data.write(to: target.destination, options: .atomic)
            } catch {
                throw .localFault(.unclassifiedTransportOutcome)
            }
            return DownloadReceipt(
                file: target.destination, byteCount: UInt64(data.count), contentType: nil, serverDate: .unknown(.notReportedByServer))
        case .failure(let failure):
            throw failure
        }
    }
}

/// How a scripted download answers.
enum ScriptedImageAnswer: Sendable {
    /// These bytes.
    case bytes(Data)
    /// These bytes once the rig's clock moved by the duration.
    case after(Duration, Data)
    /// This failure.
    case failure(NetworkFailure)
}

/// The script and the requests of `ScriptedImageTransfers`.
private struct ScriptedImageState {
    /// Answers by path.
    var answers: [String: ScriptedImageAnswer] = [:]
    /// The clock `.after` answers wait on.
    var clock: OpenedClock?
    /// Paths requested, in order.
    var requests: [String] = []
    /// Bytes delivered per request, in order.
    var delivered: [Int] = []
}

/// The account's media repository with each `subscribe` held until the test lets it through, in the order it chooses, so
/// a test can make a subscription come back after something changed (a stale follow's, after the limit changed). Every
/// other call goes straight to the repository. A held call is a tracked wait, so the clock settles around it.
final class GatedMediaFiles: FabricUI.MediaFiles, Sendable {
    /// The repository.
    private let repository: MediaRepository
    /// The held calls, by number (1 for the first), and how many came.
    private let state = Mutex(GatedCalls())

    /// Whether releases wait too, until `letReleasesGo()`.
    private let holdsReleases: Bool

    /// A gate over `repository`; with `holdingReleases`, each release waits as well.
    init(repository: MediaRepository, holdingReleases: Bool = false) {
        self.repository = repository
        holdsReleases = holdingReleases
    }

    /// The releases waiting.
    var releasesWaiting: Int {
        state.withLock { $0.releases.count }
    }

    /// Lets every waiting release through.
    func letReleasesGo() {
        let resumers = state.withLock { calls -> [TrackedResumer<Void, Never>] in
            defer { calls.releases.removeAll() }
            return calls.releases
        }
        for resumer in resumers {
            _ = resumer.resume(returning: ())
        }
    }

    /// How many subscriptions were asked for.
    var calls: Int {
        state.withLock { $0.count }
    }

    /// Lets the `number`th subscription through (1 for the first); it must be waiting.
    func letThrough(_ number: Int) {
        let resumer = state.withLock { $0.held.removeValue(forKey: number) }
        _ = resumer?.resume(returning: ())
    }

    /// Holds the subscription until the test lets it through, then subscribes with the repository.
    func subscribe(_ request: MediaRequest, for consumer: MediaConsumer) async -> MediaSubscription {
        let number = state.withLock { calls -> Int in
            calls.count += 1
            return calls.count
        }
        await TrackedContinuation.wait { (resumer: TrackedResumer<Void, Never>) in
            state.withLock { $0.held[number] = resumer }
        }
        return await repository.subscribe(request, for: consumer)
    }

    /// Holds the subscription until the test lets it through, then subscribes with the repository under `standing`.
    func subscribe(_ request: MediaRequest, for consumer: MediaConsumer, while standing: SubscriptionStanding) async -> MediaSubscription {
        let number = state.withLock { calls -> Int in
            calls.count += 1
            return calls.count
        }
        await TrackedContinuation.wait { (resumer: TrackedResumer<Void, Never>) in
            state.withLock { $0.held[number] = resumer }
        }
        return await repository.subscribe(request, for: consumer, while: standing)
    }

    /// Releases with the repository, once let go when releases are held.
    func release(_ subscription: MediaSubscription) async {
        if holdsReleases {
            await TrackedContinuation.wait { (resumer: TrackedResumer<Void, Never>) in
                state.withLock { $0.releases.append(resumer) }
            }
        }
        await repository.release(subscription)
    }

    /// Passes the person's request on.
    func requestDownload(_ key: MediaResourceKey) async {
        await repository.requestDownload(key)
    }

    /// Opens through the repository.
    func open(_ media: CachedMedia) async throws(MediaFailure) -> Plaintext {
        try await repository.open(media)
    }

    /// Opens under a name through the repository.
    func open(_ media: CachedMedia, named name: SafeFileName) async throws(MediaFailure) -> Plaintext {
        try await repository.open(media, named: name)
    }
}

/// The calls a `GatedMediaFiles` holds.
private struct GatedCalls {
    /// How many came.
    var count = 0
    /// The ones waiting, by number.
    var held: [Int: TrackedResumer<Void, Never>] = [:]
    /// The releases waiting, in order.
    var releases: [TrackedResumer<Void, Never>] = []
}
