package import FabricAPI
package import FabricCore
internal import Synchronization

/// Live byte counts: transfer progress by `TransferID`, and received response bytes by the caller's
/// `TraceID` (ES 1.3.8, backbone 6.4, attack R1-P2).
///
/// The sync engine subscribes with its request's trace before it sends and forwards each count to the
/// supervisor as liveness, so a slow download is progress, not a stall; the media and send paths subscribe
/// by transfer for their progress bars. Each key publishes at most 10 times a second, plus the final count;
/// streams buffer only the newest value, and nothing is persisted (after a restart the UI shows "resuming"
/// until bytes flow). A `Mutex`-guarded class because the transport reports from its own threads.
///
/// No continuation is ever yielded to while `state` is held: a yield resumes the waiting task and so needs
/// that task's status lock, while a task being cancelled holds its status lock and runs the stream's
/// `onTermination`, which takes `state` to unsubscribe. Yielding under `state` therefore deadlocked against a
/// cancellation (the sync engine cancelling a request's byte follower while the transport published).
/// Publishers take the recipients under `state` and yield after releasing it, all under `delivery`, which
/// keeps one key's values in the order they were recorded and is never taken by `onTermination`.
package final class TransferProgressBoard: Sendable {
    /// Subscribers and the latest values; never held while yielding.
    private let state = Mutex(BoardState())
    /// Serialises publications so values reach subscribers in recording order; held while yielding, so only
    /// publishers take it, and always before `state`.
    private let delivery = Mutex(())
    /// The coordinator's clock, for the publication rate.
    private let clock: NetClock

    /// The fastest a key publishes.
    static let minimumInterval: Duration = .milliseconds(100)

    /// An empty board on `clock`.
    package init(clock: NetClock) {
        self.clock = clock
    }

    /// The progress of one transfer, starting with its latest value when it is running.
    package func progress(of transfer: TransferID) -> AsyncStream<TransferProgress> {
        let (stream, continuation) = AsyncStream.makeStream(of: TransferProgress.self, bufferingPolicy: .bufferingNewest(1))
        let id = state.withLock { state in
            state.subscribe(continuation, to: .transfer(transfer), replaying: state.latestTransfer[transfer])
        }
        continuation.onTermination = { [weak self] _ in self?.state.withLock { $0.unsubscribe(id) } }
        return stream
    }

    /// The received byte counts of every request carrying `trace`, starting with the latest one.
    package func receivedBytes(of trace: TraceID) -> AsyncStream<ReceivedBytes> {
        let (stream, continuation) = AsyncStream.makeStream(of: ReceivedBytes.self, bufferingPolicy: .bufferingNewest(1))
        let id = state.withLock { state in
            state.subscribe(continuation, to: .trace(trace), replaying: state.latestReceived[trace])
        }
        continuation.onTermination = { [weak self] _ in self?.state.withLock { $0.unsubscribe(id) } }
        return stream
    }

    /// Records the received total of a request; published when due or `final`.
    func recordReceived(_ total: Int, trace: RequestTrace, publication: Publication) {
        let now = clock.now
        let value = ReceivedBytes(trace: trace, total: total)
        delivery.withLock { _ in
            let recipients = state.withLock { state in
                state.latestReceived[trace.id] = value
                return state.due(.trace(trace.id), now: now, publication: publication)
                    ? state.receivedRecipients(of: .trace(trace.id)) : []
            }
            recipients.forEach { $0.yield(value) }
        }
    }

    /// Forgets the running count of `trace` once its request ended.
    func endReceived(trace: TraceID) {
        state.withLock { state in
            state.latestReceived[trace] = nil
            state.lastPublished[.trace(trace)] = nil
        }
    }

    /// Records a transfer's progress; published when due or `final`.
    func recordTransfer(_ progress: TransferProgress, of transfer: TransferID, publication: Publication) {
        let now = clock.now
        delivery.withLock { _ in
            let recipients = state.withLock { state in
                state.latestTransfer[transfer] = progress
                return state.due(.transfer(transfer), now: now, publication: publication)
                    ? state.transferRecipients(of: .transfer(transfer)) : []
            }
            recipients.forEach { $0.yield(progress) }
        }
    }

    /// Forgets the running progress of a finished transfer.
    func endTransfer(_ transfer: TransferID) {
        state.withLock { state in
            state.latestTransfer[transfer] = nil
            state.lastPublished[.transfer(transfer)] = nil
        }
    }
}

/// How far one transfer has come.
package struct TransferProgress: Sendable, Hashable {
    /// Bytes moved so far.
    package let completedBytes: Int64
    /// The size, when the transfer knows it (`Content-Length` or the staged file's size).
    package let totalBytes: Knowledge<Int64>

    /// Progress of `completedBytes` out of `totalBytes`.
    package init(completedBytes: Int64, totalBytes: Knowledge<Int64>) {
        self.completedBytes = completedBytes
        self.totalBytes = totalBytes
    }
}

/// Response bytes received by one request.
package struct ReceivedBytes: Sendable, Hashable {
    /// The request.
    package let trace: RequestTrace
    /// Body bytes received so far.
    package let total: Int

    /// `total` bytes received by `trace`.
    package init(trace: RequestTrace, total: Int) {
        self.trace = trace
        self.total = total
    }
}

/// Whether a value must be published regardless of the rate limit.
enum Publication: Sendable, Equatable {
    /// Published when the key's interval has passed.
    case whenDue
    /// Always published (the last value of a request or transfer).
    case final
}

/// What a subscription follows.
private enum BoardKey: Hashable {
    /// A transfer.
    case transfer(TransferID)
    /// A request trace.
    case trace(TraceID)
}

/// One subscriber.
private enum Subscriber {
    /// A transfer progress stream.
    case transfer(AsyncStream<TransferProgress>.Continuation)
    /// A received-bytes stream.
    case received(AsyncStream<ReceivedBytes>.Continuation)
}

/// The board's mutable state.
private struct BoardState {
    /// Subscribers by key and subscription number.
    var subscribers: [BoardKey: [Int: Subscriber]] = [:]
    /// The key of each subscription number.
    var keys: [Int: BoardKey] = [:]
    /// The latest progress of running transfers.
    var latestTransfer: [TransferID: TransferProgress] = [:]
    /// The latest count of running requests by trace.
    var latestReceived: [TraceID: ReceivedBytes] = [:]
    /// When each key last published.
    var lastPublished: [BoardKey: NetInstant] = [:]
    /// The next subscription number.
    var nextID = 0

    /// Adds a transfer subscriber and replays the latest value. Yielding under the lock is safe here because
    /// the stream has not been handed out yet, so no task can be waiting on it.
    mutating func subscribe(
        _ continuation: AsyncStream<TransferProgress>.Continuation, to key: BoardKey, replaying latest: TransferProgress?
    ) -> Int {
        latest.map { _ = continuation.yield($0) }
        return add(.transfer(continuation), to: key)
    }

    /// Adds a received-bytes subscriber and replays the latest value, under the lock for the same reason as
    /// the transfer variant.
    mutating func subscribe(
        _ continuation: AsyncStream<ReceivedBytes>.Continuation, to key: BoardKey, replaying latest: ReceivedBytes?
    ) -> Int {
        latest.map { _ = continuation.yield($0) }
        return add(.received(continuation), to: key)
    }

    /// Removes a subscription.
    mutating func unsubscribe(_ id: Int) {
        guard let key = keys.removeValue(forKey: id) else {
            return
        }
        subscribers[key]?[id] = nil
        if subscribers[key]?.isEmpty == true {
            subscribers[key] = nil
        }
    }

    /// Whether `key` may publish at `now`; records the publication when it may.
    mutating func due(_ key: BoardKey, now: NetInstant, publication: Publication) -> Bool {
        let allowed: Bool =
            switch publication {
            case .final: true
            case .whenDue: lastPublished[key].map { $0.advanced(by: TransferProgressBoard.minimumInterval) <= now } ?? true
            }
        if allowed {
            lastPublished[key] = now
        }
        return allowed
    }

    /// The transfer progress streams following `key`, for the caller to yield to once the lock is released.
    func transferRecipients(of key: BoardKey) -> [AsyncStream<TransferProgress>.Continuation] {
        (subscribers[key]?.values).map { subscribers in
            subscribers.compactMap { subscriber in
                guard case .transfer(let continuation) = subscriber else {
                    return nil
                }
                return continuation
            }
        } ?? []
    }

    /// The received-bytes streams following `key`, for the caller to yield to once the lock is released.
    func receivedRecipients(of key: BoardKey) -> [AsyncStream<ReceivedBytes>.Continuation] {
        (subscribers[key]?.values).map { subscribers in
            subscribers.compactMap { subscriber in
                guard case .received(let continuation) = subscriber else {
                    return nil
                }
                return continuation
            }
        } ?? []
    }

    /// Registers a subscriber.
    private mutating func add(_ subscriber: Subscriber, to key: BoardKey) -> Int {
        nextID += 1
        subscribers[key, default: [:]][nextID] = subscriber
        keys[nextID] = key
        return nextID
    }
}
