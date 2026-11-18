import FabricAPI
import FabricCore
import FabricMedia
import FabricPresentation
import FabricStore
import FabricSync
import FabricTestScratch
import FabricUI
import FabricTestTime
import Foundation
import Synchronization

/// A frame scheduler the test drives by hand: clients ask for frames, `tick()` runs one frame for every client
/// that asked, and `nextRequest()` suspends until some client asks, so tests count frames instead of timing them.
/// `GalleryDriver` runs frames until a condition holds and fails once the gallery's work has stopped without it.
@MainActor
final class GalleryFrames: FrameScheduling {
    /// The clients that asked for the next frame, in order.
    private var pending: [any FrameClient] = []
    /// The number of the last frame run.
    private var frameNumber: UInt64 = 0
    /// Tests waiting for a request.
    private var waiters: [CheckedContinuation<Void, Never>] = []

    /// A scheduler with no requests.
    init() {}

    /// Records the request of `client` once per frame and wakes waiting tests.
    func requestFrame(for client: any FrameClient) {
        guard !pending.contains(where: { $0 === client }) else {
            return
        }
        pending.append(client)
        wakeAll()
    }

    /// Runs one frame for every client that asked.
    func tick() {
        frameNumber += 1
        let clients = pending
        pending.removeAll()
        for client in clients {
            client.frame(FrameTick(number: frameNumber))
        }
    }

    /// Whether some client asked for a frame that has not run yet.
    var hasRequests: Bool {
        !pending.isEmpty
    }

    /// Suspends until some client asks for a frame (at once when one already has) or the test is cancelled. Only a
    /// caller that knows a request is coming waits here (`GalleryDriver`): nothing else ends the wait.
    func nextRequest() async {
        guard pending.isEmpty, !Task.isCancelled else {
            return
        }
        await withTaskCancellationHandler {
            await withCheckedContinuation { waiters.append($0) }
        } onCancel: {
            Task { @MainActor in self.wakeAll() }
        }
    }

    /// Wakes every waiting test.
    private func wakeAll() {
        let waiting = waiters
        waiters.removeAll()
        for waiter in waiting {
            waiter.resume()
        }
    }
}

/// One page of older history that the fake server holds.
struct OlderPage: Sendable {
    /// The events, oldest first.
    let events: [GalleryEvent]
    /// The token of the page before this one, absent for the page that reaches the room's start.
    let end: String?
}

/// A pagination controller stand-in that fills the gap it is asked about with the next older page of the fake
/// server, through the same timeline merge a real `/messages` page uses, and records every demand.
///
/// It answers `nothingToFill`, because `PaginationReport` has no public initialiser; the gallery reads progress
/// from the commit the merge made, not from the result, so the answer only tells it the request ended.
final class FillingPagination: PaginationRequesting, Sendable {
    /// The store the pages go into.
    private let store: GalleryStore
    /// The room.
    private let room: RoomId
    /// The pages not yet served and the demands received.
    private let state: Mutex<ServerState>

    /// A server holding `pages`, newest of the older pages first.
    init(store: GalleryStore, room: RoomId, pages: [OlderPage]) {
        self.store = store
        self.room = room
        state = Mutex(ServerState(pages: pages, demands: []))
    }

    /// The demands received, in order.
    var demands: [PaginationDemand] {
        state.withLock { $0.demands }
    }

    /// Serves the next older page into the demanded gap.
    func paginate(_ demand: PaginationDemand) async -> PaginationResult {
        let page = state.withLock { state -> OlderPage? in
            state.demands.append(demand)
            return state.pages.isEmpty ? nil : state.pages.removeFirst()
        }
        guard case .visibleGap(let gap, _) = demand, let page else {
            return .nothingToFill
        }
        do {
            try await store.fill(gap, with: page.events, in: room, end: page.end)
        } catch {
            return .failing(gap, .storageTransient)
        }
        return .nothingToFill
    }
}

/// The fake server's state.
private struct ServerState: Sendable {
    /// Pages not yet served.
    var pages: [OlderPage]
    /// Demands received.
    var demands: [PaginationDemand]
}

/// A transfer sender that answers every download with bytes derived from its path and records the paths.
final class EchoingTransfers: TransferSender, Sendable {
    /// The request paths seen so far.
    private let seen = Mutex<[String]>([])
    /// How many downloads to come the server answers 503.
    private let refusals = Mutex(0)
    /// Whether downloads are held, the downloads held, and who waits for one to be held.
    private let holds = Mutex<(holding: Bool, held: [TrackedResumer<Void, Never>], waiting: [TrackedResumer<Void, Never>])>((false, [], []))

    /// A sender with nothing recorded.
    init() {}

    /// The request paths, in order.
    var requests: [String] {
        seen.withLock { $0 }
    }

    /// The next `count` downloads are answered 503, as a server that is briefly unavailable answers.
    func refuseNext(_ count: Int) {
        refusals.withLock { $0 = count }
    }

    /// Holds every download to come, once recorded, until `releaseHeld()`: a fetch that stays under way.
    func hold() {
        holds.withLock { $0.holding = true }
    }

    /// Lets every held download go on, and holds no more.
    func releaseHeld() {
        let held = holds.withLock { state in
            state.holding = false
            defer { state.held = [] }
            return state.held
        }
        for resumer in held {
            _ = resumer.resume(returning: ())
        }
    }

    /// Returns once a download is held.
    func untilHeld() async {
        await TrackedContinuation.wait(endingOnCancelWith: ()) { resumer in
            let now = holds.withLock { state in
                if state.held.isEmpty {
                    state.waiting.append(resumer)
                    return false
                }
                return true
            }
            if now {
                _ = resumer.resume(returning: ())
            }
        }
    }

    /// Uploads are not part of these tests.
    func upload(_ request: UploadRequest, progress: TransferID) async throws(NetworkFailure) -> UploadReceipt {
        throw .localFault(.unclassifiedTransportOutcome)
    }

    /// Writes `bytes of <path>` to the destination.
    func download(_ request: DownloadRequest, into target: DownloadTarget, progress: TransferID) async throws(NetworkFailure)
        -> DownloadReceipt
    {
        let path = request.download.path.encoded
        seen.withLock { $0.append(path) }
        let refused = refusals.withLock { count in
            defer { count = max(0, count - 1) }
            return count > 0
        }
        if refused {
            throw .serverUnavailable(status: 503)
        }
        if holds.withLock({ $0.holding }) {
            await TrackedContinuation.wait(endingOnCancelWith: ()) { resumer in
                let waiting = holds.withLock { state in
                    state.held.append(resumer)
                    defer { state.waiting = [] }
                    return state.waiting
                }
                for watcher in waiting {
                    _ = watcher.resume(returning: ())
                }
            }
        }
        let data = Data("bytes of \(path)".utf8)
        do {
            try data.write(to: target.destination, options: .atomic)
        } catch {
            throw .localFault(.unclassifiedTransportOutcome)
        }
        return DownloadReceipt(
            file: target.destination, byteCount: UInt64(data.count), contentType: nil, serverDate: .unknown(.notReportedByServer))
    }
}

/// Fabric's own staged uploads: none.
struct NoStagedUploads: OutgoingMediaReader {
    /// Nothing is staged.
    func stagedFile(for uri: MxcUri) async -> Knowledge<StagedCiphertext> {
        .confirmedAbsent
    }

    /// Nothing to mark.
    func markImported(_ uri: MxcUri) async {}
}

/// A media repository over a scratch cache and `EchoingTransfers`, with its `run()` loop running for the duration
/// of a test body, on a manual time source: no timer of the repository fires unless the test moves `time`.
struct GalleryMediaHarness: Sendable {
    /// The time the repository runs on.
    let time: ManualTimeSource
    /// The scripted downloads.
    let transfers: EchoingTransfers
    /// The disk cache.
    let cache: DiskMediaCache
    /// The repository under test.
    let repository: MediaRepository

    /// Runs `body` against a fresh repository whose loop runs until the body returns.
    static func with<Result: Sendable>(_ body: @MainActor @Sendable (GalleryMediaHarness) async throws -> Result) async throws -> Result {
        try await withScratchDirectory(named: "gallery-media") { root in
            let time = ManualTimeSource()
            let transfers = EchoingTransfers()
            // The account's cache directory, which the owner makes at acquisition; the cache makes only `media/` in it.
            try FileManager.default.createDirectory(at: root.appending(path: "cache", directoryHint: .isDirectory), withIntermediateDirectories: false)
            let cache = DiskMediaCache(directory: root.appending(path: "cache/media", directoryHint: .isDirectory))
            let repository = MediaRepository(
                MediaDependencies(
                    scope: .account(GalleryIDs.account), homeserver: try ServerName("example.org"), generation: .authenticated,
                    transfers: transfers, cache: cache, decoded: DecodedImageCache(caps: DecodedCacheCaps(content: 64 << 20, avatars: 8 << 20)),
                    gate: DecodeGate(), outgoing: NoStagedUploads(),
                    temporary: TemporaryPlaintextArea(root: root.appending(path: "tmp", directoryHint: .isDirectory), processID: 1),
                    time: time.timeSource))
            let harness = GalleryMediaHarness(time: time, transfers: transfers, cache: cache, repository: repository)
            return try await withThrowingTaskGroup(of: Void.self) { group in
                group.addTask { await repository.run(memoryPressure: MemoryPressureFeed.none()) }
                do {
                    let result = try await body(harness)
                    group.cancelAll()
                    return result
                } catch {
                    group.cancelAll()
                    throw error
                }
            }
        }
    }

    /// The cache digest of the original of `uri`.
    func originalDigest(of uri: MxcUri) throws -> MediaKeyDigest {
        try MediaResourceKey(source: .plain(uri), variant: .original).digest
    }
}

/// An eviction sink that records the URIs it was asked to evict, one entry per request.
final class RecordingEviction: MediaEvicting, Sendable {
    /// The requests in order.
    private let calls = Mutex<[[MxcUri]]>([])

    /// A recorder with nothing recorded.
    init() {}

    /// The requests, in order.
    var requests: [[MxcUri]] {
        calls.withLock { $0 }
    }

    /// Records the request.
    func evict(_ uris: [MxcUri]) async throws(MediaStorageFailure) {
        calls.withLock { $0.append(uris) }
    }
}

/// A pagination controller stand-in whose server cannot fill any gap: it records the demand and answers
/// `unavailable`.
final class UnavailablePagination: PaginationRequesting, Sendable {
    /// The demands received.
    private let received = Mutex<[PaginationDemand]>([])

    /// A stand-in with nothing received.
    init() {}

    /// The demands, in order.
    var demands: [PaginationDemand] {
        received.withLock { $0 }
    }

    /// Records the demand and reports the gap unavailable.
    func paginate(_ demand: PaginationDemand) async -> PaginationResult {
        received.withLock { $0.append(demand) }
        guard case .visibleGap(let gap, _) = demand else {
            return .nothingToFill
        }
        return .unavailable(gap)
    }
}
