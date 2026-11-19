import FabricAPI
import FabricCore
import FabricCrypto
import FabricJSON
import FabricMedia
import FabricTestScratch
import FabricTestTime
import Foundation
import Synchronization

/// A media repository over a fake transfer sender, a scratch cache and a manual time source, with its `run()` loop
/// running as a tracked root of the source's activity for the duration of a test body, so `time.settle()` and
/// `time.advance(by:)` return once everything the repository set in motion has reached its next wait.
struct RepositoryHarness: Sendable {
    /// The scratch folder holding the cache and the temporary area.
    let root: URL
    /// The repository's clocks and the activity its work is counted in.
    let time: ManualTimeSource
    /// The scripted downloads.
    let transfers: FakeTransfers
    /// Fabric's own staged uploads.
    let outgoing: FakeOutgoing
    /// The disk cache.
    let cache: DiskMediaCache
    /// The decoded images.
    let decoded: DecodedImageCache
    /// The temporary plaintext area.
    let area: TemporaryPlaintextArea
    /// The repository under test.
    let repository: MediaRepository
    /// The state recorders started by `record(_:)`, stopped when the test body returns.
    let recorders: RecorderSet

    /// The homeserver of the tests' media.
    static let server = "example.org"

    /// Runs `body` against a fresh repository whose loop runs until the body returns; `generation` is the
    /// endpoint family the persisted server facts name (authenticated unless a test is about another), and the
    /// repository's own work counts in `census`.
    static func with<Result: Sendable>(
        budgets: CacheBudgets = CacheBudgets(), generation: MediaEndpointGeneration = .authenticated, census: ResourceCensus = .standalone(),
        downloadLimit: DownloadLimitSource = DownloadLimitSource(.unadvertised), _ body: @Sendable (RepositoryHarness) async throws -> Result
    ) async throws -> Result {
        try await withScratchDirectory(named: "media-repository") { root in
            let time = ManualTimeSource()
            let transfers = FakeTransfers()
            let outgoing = FakeOutgoing()
            // The account's cache directory, which the owner makes at acquisition; the cache makes only `media/` in it.
            try FileManager.default.createDirectory(at: root.appending(path: "cache", directoryHint: .isDirectory), withIntermediateDirectories: false)
            let cache = DiskMediaCache(directory: root.appending(path: "cache/media", directoryHint: .isDirectory), budgets: budgets)
            let decoded = DecodedImageCache(caps: DecodedCacheCaps(content: 64 << 20, avatars: 8 << 20))
            let area = TemporaryPlaintextArea(root: root.appending(path: "tmp", directoryHint: .isDirectory), processID: 1)
            let repository = MediaRepository(
                MediaDependencies(
                    scope: .account(try AccountKey("00112233445566778899aabbccddeeff")), homeserver: try ServerName(server),
                    generation: generation, transfers: transfers, cache: cache, decoded: decoded, gate: DecodeGate(),
                    outgoing: outgoing, temporary: area, time: time.timeSource, census: census, downloadLimit: downloadLimit))
            let harness = RepositoryHarness(
                root: root, time: time, transfers: transfers, outgoing: outgoing, cache: cache, decoded: decoded, area: area,
                repository: repository, recorders: RecorderSet())
            let loop = time.activity.root("media.repository") { await repository.run(memoryPressure: MemoryPressureFeed.none()) }
            let outcome: Swift.Result<Result, any Error>
            do {
                outcome = .success(try await body(harness))
            } catch {
                outcome = .failure(error)
            }
            await harness.recorders.stopAll()
            loop.cancel()
            await loop.value
            return try outcome.get()
        }
    }

    /// A plain content URI on the test server.
    static func uri(_ mediaID: String) throws -> MxcUri {
        try MxcUri("mxc://\(server)/\(mediaID)")
    }

    /// The authenticated download path of `mediaID`.
    static func downloadPath(_ mediaID: String) -> String {
        "/_matrix/client/v1/media/download/\(server)/\(mediaID)"
    }

    /// The legacy download path of `mediaID` (servers before v1.11).
    static func legacyDownloadPath(_ mediaID: String) -> String {
        "/_matrix/media/v3/download/\(server)/\(mediaID)"
    }

    /// The authenticated thumbnail path of `mediaID` in `bucket`, query included.
    static func thumbnailPath(_ mediaID: String, _ bucket: ThumbnailBucket) -> String {
        "/_matrix/client/v1/media/thumbnail/\(server)/\(mediaID)?width=\(bucket.width)&height=\(bucket.height)&method="
            + (bucket.method == .crop ? "crop" : "scale")
    }

    /// Records every state `subscription` delivers from now on, on a tracked task of the harness's activity.
    func record(_ subscription: MediaSubscription) -> StateRecorder {
        let recorder = StateRecorder.recording(subscription, in: time.activity)
        recorders.add(recorder)
        return recorder
    }

    /// The names of the files left in the temporary plaintext area.
    func plaintextLeftovers() -> [String] {
        (try? FileManager.default.contentsOfDirectory(atPath: area.directory.path(percentEncoded: false))) ?? []
    }
}

/// An `OutgoingMediaReader` holding staged ciphertext by URI and recording imports.
final class FakeOutgoing: OutgoingMediaReader, Sendable {
    /// Staged files and imports.
    private let state = Mutex(OutgoingState())

    /// Nothing staged.
    init() {}

    /// Stages `ciphertext` for `uri`, sent to the server as `sent` says (its ciphertext unless a test says otherwise).
    func stage(_ ciphertext: StagedCiphertext, for uri: MxcUri, sent: OwnUploadForm = .ciphertext) {
        state.withLock { $0.staged[uri] = OwnUpload(staged: ciphertext, sent: sent) }
    }

    /// The URIs marked imported, in order.
    var imported: [MxcUri] {
        state.withLock { $0.imported }
    }

    /// The staged file of `uri`.
    func stagedFile(for uri: MxcUri) async -> Knowledge<OwnUpload> {
        state.withLock { $0.staged[uri].map(Knowledge.known) ?? .confirmedAbsent }
    }

    /// Records the import.
    func markImported(_ uri: MxcUri) async {
        state.withLock { $0.imported.append(uri) }
    }
}

/// The state of the fake reader.
private struct OutgoingState {
    /// Staged files by URI.
    var staged: [MxcUri: OwnUpload] = [:]
    /// Imports.
    var imported: [MxcUri] = []
}

/// Every state one subscription delivered, recorded by a tracked task: the task is idle only while it waits for the
/// next state, so after `time.settle()` or `time.advance(by:)` the recorder holds every state the repository published
/// and a test reads the latest without waiting on the stream (a missing state fails the test instead of hanging it).
final class StateRecorder: Sendable {
    /// The states so far, oldest first.
    private let states = Mutex<[MediaFetchState]>([])
    /// The recording task, once started.
    private let loop = Mutex<Task<Void, Never>?>(nil)

    /// A recorder of nothing yet.
    private init() {}

    /// A recorder of `subscription` whose task is a tracked root of `activity`.
    static func recording(_ subscription: MediaSubscription, in activity: Activity) -> StateRecorder {
        let recorder = StateRecorder()
        let task = activity.root("media.states") {
            for await state in subscription.states {
                recorder.states.withLock { $0.append(state) }
            }
        }
        recorder.loop.withLock { $0 = task }
        return recorder
    }

    /// The state delivered last, `nil` before the first.
    var latest: MediaFetchState? {
        states.withLock { $0.last }
    }

    /// Every state delivered so far, oldest first.
    var all: [MediaFetchState] {
        states.withLock { $0 }
    }

    /// Ends the recording and waits for its task.
    func stop() async {
        let task = loop.withLock { $0 }
        task?.cancel()
        await task?.value
    }
}

/// The recorders of one harness.
final class RecorderSet: Sendable {
    /// The recorders started.
    private let recorders = Mutex<[StateRecorder]>([])

    /// No recorder yet.
    init() {}

    /// Keeps `recorder` for `stopAll()`.
    func add(_ recorder: StateRecorder) {
        recorders.withLock { $0.append(recorder) }
    }

    /// Stops every recorder.
    func stopAll() async {
        for recorder in recorders.withLock({ $0 }) {
            await recorder.stop()
        }
    }
}

/// The first state of `subscription` that satisfies `predicate`, or `nil` when the stream ends first.
func firstState(of subscription: MediaSubscription, where predicate: (MediaFetchState) -> Bool) async -> MediaFetchState? {
    for await state in subscription.states where predicate(state) {
        return state
    }
    return nil
}

/// Whether a state is ready.
func isReady(_ state: MediaFetchState) -> Bool {
    if case .ready = state { true } else { false }
}

/// Whether a state is failed.
func isFailed(_ state: MediaFetchState) -> Bool {
    if case .failed = state { true } else { false }
}

/// Whether a state is final for the fetch: ready or failed, so a test that expects one of them ends at the
/// other instead of waiting for its time limit.
func isSettled(_ state: MediaFetchState) -> Bool {
    isReady(state) || isFailed(state)
}

/// Encrypts `plaintext` with the attachment cipher and returns the ciphertext and its encryption.
func encryptAttachment(_ plaintext: Data) throws -> EncryptedFixture {
    var sink = MemoryAttachmentSink()
    let encryption = try AttachmentCipher.encrypt(source: FixtureBytes(data: plaintext), into: &sink)
    return EncryptedFixture(ciphertext: Data(sink.bytes), encryption: encryption)
}

/// Ciphertext and what opens it.
struct EncryptedFixture: Sendable {
    /// The ciphertext.
    let ciphertext: Data
    /// Key, IV and hash.
    let encryption: AttachmentEncryption
}

/// Bytes in memory as a byte source.
struct FixtureBytes: JSONByteSource {
    /// The bytes.
    let data: Data

    /// The count.
    var byteCount: Int { data.count }

    /// A range.
    func read(_ range: Range<Int>) throws(JSONByteSourceError) -> [UInt8] {
        Array(data[range])
    }
}

/// Labels appended by concurrent tasks, in order.
final class OrderRecorder: Sendable {
    /// The labels.
    private let state = Mutex<[String]>([])

    /// Appends a label.
    func append(_ label: String) {
        state.withLock { $0.append(label) }
    }

    /// The labels so far.
    var labels: [String] {
        state.withLock { $0 }
    }
}
