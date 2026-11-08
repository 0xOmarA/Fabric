import FabricAPI
import FabricCore
import FabricJSON
import FabricSync
import FabricTestScratchTesting
import FabricTestTime
import Foundation
import Synchronization
import Testing

/// On-demand presence reads (`PresenceReads`; spec `presence.md`: "clients can fetch up to date last active times by
/// explicitly requesting the presence for a given user"): one `GET /presence/{userId}/status` per user at a time, its
/// answer merged into the lease's maps unless a newer sync report arrived while it was under way.
@Suite(.scratchDirectory)
struct PresenceReadsTests {
    /// Alice.
    static let alice = try! UserId("@alice:example.org")
    /// The account.
    static let account = try! AccountKey("0123456789abcdef0123456789abcdef")

    /// A read answers with `last_active_ago` 5000 and a status message: one request, and the map holds the report with the
    /// last-active instant five seconds before the read was asked.
    @Test func presenceFetchedOnDemandUpdatesTheMapWithFreshLastActive() async throws {
        // Arrange
        let server = HeldPresenceServer()
        let time = ManualTimeSource().timeSource
        let asked = time.continuousNow
        let ephemeral = EphemeralState()
        let reads = PresenceReads(sender: server, account: Self.account, ephemeral: ephemeral, time: time)
        let reading = Task { await reads.refresh(Self.alice) }
        await server.requests(atLeast: 1)

        // Act
        server.answer(#"{"presence":"online","last_active_ago":5000,"status_msg":"lunch","currently_active":true}"#)
        let outcome = await reading.value
        let report = ephemeral.snapshot().presence[Self.alice]

        // Assert
        #expect(outcome == .merged)
        #expect(server.paths == ["/_matrix/client/v3/presence/@alice:example.org/status"])
        #expect(report?.state == "online")
        #expect(report?.currentlyActive == true)
        #expect(report?.statusMessage == "lunch")
        #expect(report?.lastActive == .at(asked.advanced(by: .seconds(-5))))
    }

    /// A sync report that arrives while a read is under way is newer than the read's answer: the answer is dropped and
    /// the sync report stays.
    @Test func presenceReadOlderThanASyncReportDoesNotOverwriteIt() async throws {
        // Arrange
        let local = try await LocalEngine.make()
        let sync = GatedSyncServer()
        let server = HeldPresenceServer()
        let time = ManualTimeSource().timeSource
        let asked = time.continuousNow
        let ephemeral = EphemeralState()
        let stop = SyncStopSwitch()
        let engine = SyncEngine(parts: local.parts(sender: sync, time: time, ephemeral: ephemeral), stop: stop)
        let reads = PresenceReads(sender: server, account: Self.account, ephemeral: ephemeral, time: time)
        let running = Task { try await engine.run() }
        let reading = Task { await reads.refresh(Self.alice) }
        await server.requests(atLeast: 1)
        let report = SyntheticSync.presence(sender: Self.alice.rawValue, content: #"{"presence":"unavailable","status_msg":"away"}"#)
        sync.release(SyntheticSync.response(nextBatch: "s1", presence: [report]), receivedAt: asked.advanced(by: .seconds(1)))
        await sync.requests(atLeast: 2)

        // Act
        server.answer(#"{"presence":"online","last_active_ago":0}"#)
        let outcome = await reading.value
        let kept = ephemeral.snapshot().presence[Self.alice]
        stop.request(.terminating)
        _ = await running.result

        // Assert
        #expect(outcome == .olderThanKnown)
        #expect(kept?.state == "unavailable")
        #expect(kept?.statusMessage == "away")
    }

    /// Two callers asking for Alice while one read is under way share it: one request, the same outcome for both.
    @Test func presenceReadsOfOneUserShareOneRequest() async throws {
        // Arrange
        let server = HeldPresenceServer()
        let time = ManualTimeSource().timeSource
        let reads = PresenceReads(sender: server, account: Self.account, ephemeral: EphemeralState(), time: time)
        let first = Task { await reads.refresh(Self.alice) }
        await server.requests(atLeast: 1)
        let second = Task { await reads.refresh(Self.alice) }
        await reads.awaitCallers(atLeast: 2, of: Self.alice)

        // Act
        server.answer(#"{"presence":"offline"}"#)
        let outcomes = [await first.value, await second.value]

        // Assert
        #expect(outcomes == [.merged, .merged])
        #expect(server.paths.count == 1)
    }
}

/// A homeserver that holds each presence read until the test answers it, recording the paths.
final class HeldPresenceServer: RequestSender {
    /// The held request, the paths and the arrival waiters.
    private let state = Mutex(HeldPresenceState())

    /// No requests yet.
    init() {}

    /// The decoded paths of the requests so far.
    var paths: [String] {
        state.withLock { $0.paths }
    }

    /// Answers every held request with `body`.
    func answer(_ body: String) {
        let held = state.withLock { state -> [CheckedContinuation<[UInt8], Never>] in
            defer { state.held = [] }
            return state.held
        }
        held.forEach { $0.resume(returning: Array(body.utf8)) }
    }

    /// Returns once at least `count` requests are held or were answered.
    func requests(atLeast count: Int) async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let ready = state.withLock { state -> Bool in
                guard state.paths.count < count else {
                    return true
                }
                state.waiters.append(HeldPresenceWaiter(count: count, continuation: continuation))
                return false
            }
            if ready {
                continuation.resume()
            }
        }
    }

    /// Holds a presence read; everything else fails.
    func send<E: Endpoint>(_ endpoint: E, scope: RequestScope, options: SendOptions) async throws(NetworkFailure) -> Received<E.Response> {
        guard endpoint is GetPresence else {
            throw .localFault(.unclassifiedTransportOutcome)
        }
        let body = await withCheckedContinuation { (continuation: CheckedContinuation<[UInt8], Never>) in
            let reached = state.withLock { state -> [HeldPresenceWaiter] in
                state.paths.append(endpoint.target.removingPercentEncoding ?? endpoint.target)
                state.held.append(continuation)
                let reached = state.waiters.filter { $0.count <= state.paths.count }
                state.waiters.removeAll { $0.count <= state.paths.count }
                return reached
            }
            reached.forEach { $0.continuation.resume() }
        }
        do {
            let response = try E.decode(HTTPResponse(status: 200, body: .memory(body)))
            return Received(
                value: response, receivedAt: ManualTimeSource().timeSource.continuousNow, serverDate: .unknown(.notReportedByServer),
                trace: RequestTrace(id: options.trace, attempt: 1))
        } catch {
            throw .protocolViolation(error)
        }
    }

    /// Reads go through `send`.
    func read<E: ReadEndpoint>(_ endpoint: E, scope: RequestScope, options: ReadOptions) async throws(NetworkFailure) -> Received<E.Response> {
        try await send(endpoint, scope: scope, options: options.base)
    }
}

/// The held server's state.
private struct HeldPresenceState {
    /// The requests waiting for their answer.
    var held: [CheckedContinuation<[UInt8], Never>] = []
    /// The paths so far.
    var paths: [String] = []
    /// Tests waiting for requests.
    var waiters: [HeldPresenceWaiter] = []
}

/// A test waiting for requests.
private struct HeldPresenceWaiter {
    /// The count it waits for.
    let count: Int
    /// Its continuation.
    let continuation: CheckedContinuation<Void, Never>
}
