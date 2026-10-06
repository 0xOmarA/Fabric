import FabricAPI
import FabricCore
import FabricSync
import Foundation
import Synchronization

/// Forwards every request to another sender and records the `/sync` requests the engine planned: their `since`,
/// server timeout and deadline profile, so a test asserts on the requests the engine built rather than on timing.
final class SyncRecordingSender: RequestSender {
    /// The sender that answers.
    private let inner: any RequestSender
    /// The recorded `/sync` requests, in issue order.
    private let recorded = Mutex<[RecordedSync]>([])

    /// A recorder in front of `inner`.
    init(_ inner: any RequestSender) {
        self.inner = inner
    }

    /// Records a `/sync` request, then forwards.
    func send<E: Endpoint>(_ endpoint: E, scope: RequestScope, options: SendOptions) async throws(NetworkFailure) -> Received<E.Response> {
        if let sync = endpoint as? Sync {
            recorded.withLock { $0.append(RecordedSync(since: sync.since, serverTimeout: sync.serverTimeout, profile: sync.profile)) }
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
