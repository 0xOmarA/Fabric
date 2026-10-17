import FabricAPI
import FabricCore
import FabricNet
import FabricRuntime
import FabricSync
import Foundation
import Synchronization

/// A homeserver that never sends a byte: every request waits until its task is cancelled or the yield's
/// `cancelByteLessSync` cancels it, as a black-holed long poll does. It also stands in for the coordinator's network
/// control and byte counts, recording what the runtime asked of them.
final class SilentHomeserver: RequestSender, TransferSender, ResponseByteSource, NetworkControl {
    /// The waiting requests and the record.
    private let state = Mutex(SilentState())
    /// Woken when a request starts waiting.
    private let arrived = WakeSignal()
    /// Woken when a request stops waiting.
    private let left = WakeSignal()

    /// A server with nothing waiting.
    init() {}

    /// The number of requests waiting now.
    var waiting: Int {
        state.withLock { $0.waiting.count }
    }

    /// How many requests the yields cancelled.
    var cancelledByYield: Int {
        state.withLock { $0.cancelledByYield }
    }

    /// Returns once at least `count` requests have started since the server was made.
    func waitForRequests(_ count: Int) async {
        while state.withLock({ $0.started }) < count {
            let generation = arrived.generation
            if state.withLock({ $0.started }) >= count {
                return
            }
            await arrived.wait(since: generation)
            if Task.isCancelled {
                return
            }
        }
    }

    /// Returns once no request waits.
    func waitUntilNoneWaiting() async {
        while waiting > 0 {
            let generation = left.generation
            if waiting == 0 {
                return
            }
            await left.wait(since: generation)
            if Task.isCancelled {
                return
            }
        }
    }

    /// Waits for cancellation.
    func send<E: Endpoint>(_ endpoint: E, scope: RequestScope, options: SendOptions) async throws(NetworkFailure) -> Received<E.Response> {
        try await silence(scope)
    }

    /// Waits for cancellation.
    func read<E: ReadEndpoint>(_ endpoint: E, scope: RequestScope, options: ReadOptions) async throws(NetworkFailure) -> Received<E.Response> {
        try await silence(scope)
    }

    /// Waits for cancellation.
    func upload(_ request: UploadRequest, progress: TransferID) async throws(NetworkFailure) -> UploadReceipt {
        try await silence(.anonymous(try! HomeserverURL(validating: "https://silent.invalid")))
    }

    /// Waits for cancellation.
    func download(_ request: DownloadRequest, into target: DownloadTarget, progress: TransferID) async throws(NetworkFailure) -> DownloadReceipt {
        try await silence(.anonymous(try! HomeserverURL(validating: "https://silent.invalid")))
    }

    /// No bytes ever arrive.
    func receivedBytes(of trace: TraceID) -> AsyncStream<Int> {
        AsyncStream { _ in }
    }

    /// A request it holds never received a byte.
    func hasResponseBytes(of trace: TraceID) async -> Bool {
        false
    }

    /// Nothing to follow.
    func follow(_ observations: AsyncStream<NetworkObservation>) async {
        for await _ in observations {}
    }

    /// Cancels every waiting request of `account`; none has a byte.
    func cancelByteLessSync(of account: AccountKey) async -> Int {
        let cancelled = state.withLock { state -> [CheckedContinuation<Void, Never>] in
            let matching = state.waiting.filter { $0.value.scope == .account(account) }
            matching.keys.forEach { state.waiting.removeValue(forKey: $0) }
            state.cancelledByYield += matching.count
            return matching.values.map(\.continuation)
        }
        cancelled.forEach { $0.resume() }
        left.notify()
        return cancelled.count
    }

    /// Nothing to reset.
    func ownershipAcquired() async {}

    /// Parks until cancelled, then fails with `cancelled`.
    private func silence<Value>(_ scope: RequestScope) async throws(NetworkFailure) -> Value {
        let ticket = state.withLock { $0.issue() }
        await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                let parked = state.withLock { state -> Bool in
                    guard !state.cancelled.contains(ticket) else {
                        return false
                    }
                    state.waiting[ticket] = SilentRequest(scope: scope, continuation: continuation)
                    return true
                }
                if parked {
                    arrived.notify()
                } else {
                    continuation.resume()
                }
            }
        } onCancel: {
            state.withLock { state in
                state.cancelled.insert(ticket)
                return state.waiting.removeValue(forKey: ticket)?.continuation
            }?.resume()
            left.notify()
        }
        throw .cancelled
    }
}

/// One waiting request.
private struct SilentRequest {
    /// Whose request.
    let scope: RequestScope
    /// How to end its wait.
    let continuation: CheckedContinuation<Void, Never>
}

/// The mutable part of a `SilentHomeserver`.
private struct SilentState {
    /// Waiting requests by ticket.
    var waiting: [Int: SilentRequest] = [:]
    /// Tickets cancelled before they parked.
    var cancelled: Set<Int> = []
    /// Requests started so far.
    var started = 0
    /// Requests the yields cancelled.
    var cancelledByYield = 0

    /// A fresh ticket for a starting request.
    mutating func issue() -> Int {
        started += 1
        return started
    }
}
