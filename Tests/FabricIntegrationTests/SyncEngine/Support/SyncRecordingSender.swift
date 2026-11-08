import FabricAPI
import FabricCore
import FabricSync
import FabricTestTime
import Foundation
import Synchronization

/// Forwards every request to another sender and records the `/sync` requests the engine planned: their `since`,
/// server timeout and deadline profile, so a test asserts on the requests the engine built rather than on timing.
/// A test waits for the engine to have built a number of them with `untilSyncs(atLeast:)`, resumed by the recording
/// itself, never by a poll.
final class SyncRecordingSender: RequestSender {
    /// The sender that answers.
    private let inner: any RequestSender
    /// The recorded `/sync` requests, in issue order.
    private let recorded = Mutex<[RecordedSync]>([])
    /// The number recorded, for the waits on it.
    private let count = CountWaiters()

    /// A recorder in front of `inner`.
    init(_ inner: any RequestSender) {
        self.inner = inner
    }

    /// Records a `/sync` request, then forwards.
    func send<E: Endpoint>(_ endpoint: E, scope: RequestScope, options: SendOptions) async throws(NetworkFailure) -> Received<E.Response> {
        if let sync = endpoint as? Sync {
            recorded.withLock { recorded in
                recorded.append(RecordedSync(since: sync.since, serverTimeout: sync.serverTimeout, profile: sync.profile))
                count.update(to: recorded.count)
            }
        }
        return try await inner.send(endpoint, scope: scope, options: options)
    }

    /// Forwards a read.
    func read<E: ReadEndpoint>(_ endpoint: E, scope: RequestScope, options: ReadOptions) async throws(NetworkFailure) -> Received<E.Response> {
        try await inner.read(endpoint, scope: scope, options: options)
    }

    /// The `/sync` requests so far.
    var syncs: [RecordedSync] {
        recorded.withLock { $0 }
    }

    /// Returns once the engine has built at least `target` `/sync` requests (at once when it already has), each
    /// recorded before it went to the coordinator.
    func untilSyncs(atLeast target: Int) async {
        await count.wait(atLeast: target)
    }

    /// Returns once the engine has built at least `target` `/sync` requests, or fails with
    /// `SyncRecordingFailure.idle` when `activity` (the clocks the engine runs on as tracked work) goes idle first and
    /// fewer are recorded then: nothing on the wire and nothing busy means the engine waits for a timer the test has not
    /// moved, so the request it was expected to build at once will not come.
    func untilSyncs(atLeast target: Int, failingAtIdle activity: Activity) async throws(SyncRecordingFailure) {
        let count = self.count
        let reached = await withTaskGroup(of: Bool.self, returning: Bool.self) { group in
            group.addTask {
                await count.wait(atLeast: target)
                return true
            }
            group.addTask {
                _ = await activity.idle()
                return false
            }
            let first = await group.next() ?? false
            group.cancelAll()
            return first
        }
        let built = syncs.count
        guard reached || built >= target else {
            throw .idle(built: built, expected: target)
        }
    }
}

/// Why a wait for the engine's requests ended without them.
enum SyncRecordingFailure: Error, Equatable {
    /// The engine's clocks went idle with `built` requests recorded, fewer than `expected`.
    case idle(built: Int, expected: Int)
}

/// One `/sync` request as the engine built it.
struct RecordedSync: Sendable, Equatable {
    /// `since`.
    let since: SyncToken?
    /// `timeout`.
    let serverTimeout: Duration?
    /// The deadlines.
    let profile: TimeoutProfile
}
