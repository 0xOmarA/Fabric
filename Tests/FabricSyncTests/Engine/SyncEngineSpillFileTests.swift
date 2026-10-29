import FabricAPI
import FabricCore
import FabricJSON
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricTestTime
import Foundation
import Synchronization
import Testing

/// The `/sync` spill file across crashes (backbone 2.1; attack R3-PERFORMANCE-09): a response above the spill threshold
/// arrives as `staging/spill/sync.json`, which the engine deletes once the response's final unit committed, and which
/// the next owner's acquisition deletes when a crash came first. In process, on a manual clock, with crashes injected
/// task-locally after the parse; the download that writes the file (`sync.json.partial` renamed into place) is
/// `ResponseCollectorTests`', and an acquisition over every spill name is `acquisitionDeletesEverySpillFile`'s. It
/// replaces the system crash loop `crashLoopOnLargeCatchUpKeepsOneSpillFile` (fifty host kills of one catch-up).
@Suite(.scratchDirectory)
struct SyncEngineSpillFileTests {
    /// Three runs that each crash after parsing the spilled catch-up leave exactly `sync.json` and nothing else; the
    /// run that applies it leaves the folder empty once its final unit committed (the position moved); a crash on the
    /// next spilled response leaves `sync.json` again, and the next owner's acquisition empties the folder.
    @Test func spilledCatchUpKeepsOneSpillFileAcrossCrashesUntilItsFinalUnitOrTheNextAcquisition() async throws {
        // Arrange
        let local = try await LocalEngine.make()
        let paths = local.fixture.store.paths
        let room = "!spill:example.org"
        let me = LocalEngine.me.rawValue
        let catchUp = SyntheticSync.room(
            room, state: SyntheticSync.baseState(room: room, creator: me, encrypted: false) + [SyntheticSync.ownJoin(of: room, user: me)],
            timeline: (0..<40).map { SyntheticSync.message("$spill\($0)", sender: me, body: String(repeating: "s", count: 200)) })
        let time = ManualTimeSource()
        let server = SpillingSyncServer(paths: paths, time: time.timeSource)
        server.answer(since: nil, with: SyntheticSync.response(nextBatch: "s1", joined: [catchUp]))
        let engine = SpillEngine(local: local, server: server, time: time)
        var afterCrashes: [[String]] = []

        // Act
        for _ in 0..<3 {
            try await engine.runUntilBackoff(failingAfterParse: true)
            afterCrashes.append(SpillListing.names(in: paths.spill))
        }
        try await engine.runUntilBackoff(failingAfterParse: false)
        let afterApply = SpillListing.names(in: paths.spill)
        let position = try await local.read { snapshot throws(StoreFailure) in try SpillListing.token(in: snapshot) }
        server.answer(since: "s1", with: SyntheticSync.response(nextBatch: "s2", joined: [SyntheticSync.room(room, state: [], timeline: [])]))
        try await engine.runUntilBackoff(failingAfterParse: true)
        let beforeAcquisition = SpillListing.names(in: paths.spill)
        await local.writer.release()
        _ = try await FileLeaseAcquirer(modules: local.fixture.modules).acquire(local.fixture.store, as: .app, wait: .immediate)
        let afterAcquisition = SpillListing.names(in: paths.spill)

        // Assert
        #expect(afterCrashes == [["sync.json"], ["sync.json"], ["sync.json"]])
        #expect(afterApply == [])
        #expect(position == "s1")
        #expect(beforeAcquisition == ["sync.json"])
        #expect(afterAcquisition == [])
        #expect(server.spilledResponses == 5)
    }
}

/// Runs the local engine over the spilling server on a manual clock until its first backoff, then stops it as a
/// terminating process would.
private struct SpillEngine {
    /// The engine's store and parts.
    let local: LocalEngine
    /// The server.
    let server: SpillingSyncServer
    /// The test's clock, which nothing advances: a backoff waits on it for good.
    let time: ManualTimeSource

    /// Starts an engine, with `sync.afterParse` failing in its task-local crash scope when `failingAfterParse`, waits
    /// until it backs off (the injected failure, or the unscripted request after the applied response), and stops it.
    func runUntilBackoff(failingAfterParse: Bool) async throws {
        let rules = failingAfterParse ? [CrashScopeRule(name: "sync.afterParse", match: .every, action: .fail)] : []
        try await CrashPoints.withRules(rules, world: local.fixture.rootURL) { _ in
            let backedOff = EventLatch()
            let parts = SyncEngineParts(
                store: local.fixture.store, writer: local.writer, readers: local.readers, sender: server, bytes: NoResponseBytes(),
                crypto: local.crypto, verification: local.verification, kinds: local.kinds, user: LocalEngine.me, role: .app,
                time: time.timeSource, observer: BackoffObserver(latch: backedOff), jitter: .none)
            let stop = SyncStopSwitch()
            let engine = SyncEngine(parts: parts, stop: stop)
            let running = time.activity.throwingRoot("test.spill.engine") { try await engine.run() }
            _ = await backedOff.wait()
            stop.request(.terminating)
            _ = try await running.value
        }
    }
}

/// Opens its latch the first time the engine backs off.
private struct BackoffObserver: SyncObserver {
    /// The latch.
    let latch: EventLatch

    /// Opens the latch on a backoff.
    func activity(_ activity: SyncActivity) {
        if case .backingOff = activity {
            latch.open()
        }
    }

    /// Ignored.
    func progressed(_ progress: SyncProgress) {}

    /// Ignored.
    func health(_ health: SyncHealth) {}

    /// Ignored.
    func freshness(_ freshness: StreamFreshness) {}
}

/// A `/sync` server that answers each scripted `since` with its body spilled, as the coordinator leaves a body above
/// the threshold: the bytes written to `staging/spill/sync.json` and the response read from that file. Any other
/// request fails as a local fault, which makes the engine back off.
private final class SpillingSyncServer: RequestSender {
    /// The account's paths, for the spill file.
    private let paths: AccountPaths
    /// The clock the receipts are read from.
    private let time: TimeSource
    /// The bodies by `since` (`""` for none).
    private let bodies = Mutex<[String: [UInt8]]>([:])
    /// The responses answered from the spill file.
    private let spilled = Mutex(0)

    /// A server spilling into `paths`' spill folder, stamping receipts from `time`.
    init(paths: AccountPaths, time: TimeSource) {
        self.paths = paths
        self.time = time
    }

    /// Answers requests from `since` with `body`.
    func answer(since: String?, with body: [UInt8]) {
        bodies.withLock { $0[since ?? ""] = body }
    }

    /// How many responses were read from the spill file.
    var spilledResponses: Int {
        spilled.withLock { $0 }
    }

    /// Spills and answers a scripted `/sync`; fails everything else.
    func send<E: Endpoint>(_ endpoint: E, scope: RequestScope, options: SendOptions) async throws(NetworkFailure) -> Received<E.Response> {
        guard let sync = endpoint as? Sync, let body = bodies.withLock({ $0[sync.since?.rawValue ?? ""] }) else {
            throw .localFault(.unclassifiedTransportOutcome)
        }
        let file = paths.spillFile(.sync)
        let response: E.Response
        do {
            try Data(body).write(to: file)
            response = try E.decode(HTTPResponse(status: 200, body: .source(try FileByteSource(url: file))))
        } catch {
            throw .localFault(.unclassifiedTransportOutcome)
        }
        spilled.withLock { $0 += 1 }
        return Received(
            value: response, receivedAt: time.continuousNow, serverDate: .unknown(.notReportedByServer),
            trace: RequestTrace(id: options.trace, attempt: 1))
    }

    /// Reads go through `send`.
    func read<E: ReadEndpoint>(_ endpoint: E, scope: RequestScope, options: ReadOptions) async throws(NetworkFailure) -> Received<E.Response> {
        try await send(endpoint, scope: scope, options: options.base)
    }
}

/// Reads of the spill folder and the stream position.
private enum SpillListing {
    /// The names in `folder`, sorted (none when it does not exist).
    static func names(in folder: URL) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false))) ?? []).sorted()
    }

    /// The stored streaming token, or none.
    static func token(in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> String? {
        guard case .stored(let record) = try snapshot.streamPosition(), case .streaming(let token) = record.phase else {
            return nil
        }
        return token.rawValue
    }
}
