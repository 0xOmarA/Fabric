import FabricAPI
import FabricCore
import FabricE2EE
import FabricJSON
import FabricStore
import FabricSync
import FabricTestHarness
import FabricTestTime
import FabricWork
import Foundation
import Synchronization

/// The custody mirror as a test drives it (EI 1.7): writable or unavailable (a locked keychain), and a mirror that
/// can be held behind a watermark, so a test sees when the room-event `PUT` would leave the process. Every wait
/// resumes on the matching change and returns `.cancelled` when its task is cancelled, as the runtime's does.
final class ControlledCustody: SendCustody {
    /// The state and the parked waiters.
    private let state = Mutex(CustodyState())
    /// The number of parked waits, stated inside the critical section that changed it, so a test waits for a send to
    /// reach the mirror's wait (`untilParked(_:)`) instead of reading `parked` on a timer.
    private let parkedWaits = CountWaiters()

    /// A writable mirror that holds nothing back.
    init() {}

    /// The state as last set.
    func availability() -> MirrorAvailability {
        state.withLock { $0.locked ? .unavailable : .writable }
    }

    /// Returns once the mirror is writable.
    func awaitOutboundAllowed() async {
        await wait { !$0.locked }
    }

    /// Returns once the mirror is not held and is writable; records every watermark asked for.
    func awaitMirrored(_ watermark: CustodyWatermark) async -> MirrorReadiness {
        state.withLock { $0.asked.append(watermark) }
        await wait { !$0.locked && !$0.held }
        return Task.isCancelled ? .cancelled : .mirrored
    }

    /// Makes the mirror unavailable, as a locked login keychain does.
    func lock() {
        change { $0.locked = true }
    }

    /// Makes the mirror writable again (session unlock).
    func unlock() {
        change { $0.locked = false }
    }

    /// Holds every `awaitMirrored` until `release()`.
    func hold() {
        change { $0.held = true }
    }

    /// Lets held `awaitMirrored` calls return.
    func release() {
        change { $0.held = false }
    }

    /// The watermarks `awaitMirrored` was asked for, in order.
    var asked: [CustodyWatermark] {
        state.withLock { $0.asked }
    }

    /// How many waits are parked now.
    var parked: Int {
        state.withLock { $0.waiters.count }
    }

    /// Returns `.reached` once at least `count` waits are parked at the mirror at the same time (at once when they
    /// already are), `.cancelled` when the waiting task is cancelled first: the event a test races against the
    /// request the wait should hold back. The wait is registered with `PendingWaits`, so a hang names it.
    func untilParked(_ count: Int) async -> CountWait {
        let parkedWaits = self.parkedWaits
        return await PendingWaits.shared.awaiting("\(count) waits park at the custody mirror") { await parkedWaits.wait(atLeast: count) }
    }

    /// Applies `update` and resumes the waiters it satisfies.
    private func change(_ update: (inout CustodyState) -> Void) {
        let parkedWaits = self.parkedWaits
        let resumed = state.withLock { state -> [CheckedContinuation<Void, Never>] in
            update(&state)
            let ready = state.waiters.filter { $0.value.condition(state) }
            ready.keys.forEach { state.waiters[$0] = nil }
            parkedWaits.update(to: state.waiters.count)
            return ready.values.map(\.continuation)
        }
        resumed.forEach { $0.resume() }
    }

    /// Waits until `condition` holds or the task is cancelled.
    private func wait(_ condition: @escaping @Sendable (CustodyState) -> Bool) async {
        let id = UUID()
        let parkedWaits = self.parkedWaits
        await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                let resumeNow = state.withLock { state -> Bool in
                    if condition(state) || Task.isCancelled {
                        return true
                    }
                    state.waiters[id] = CustodyWaiter(condition: condition, continuation: continuation)
                    parkedWaits.update(to: state.waiters.count)
                    return false
                }
                if resumeNow {
                    continuation.resume()
                }
            }
        } onCancel: {
            let waiter = state.withLock { state -> CustodyWaiter? in
                let removed = state.waiters.removeValue(forKey: id)
                parkedWaits.update(to: state.waiters.count)
                return removed
            }
            waiter?.continuation.resume()
        }
    }
}

/// The controlled mirror's state.
private struct CustodyState: Sendable {
    /// Whether the keychain is locked.
    var locked = false
    /// Whether `awaitMirrored` is held.
    var held = false
    /// The watermarks asked for.
    var asked: [CustodyWatermark] = []
    /// Parked waits.
    var waiters: [UUID: CustodyWaiter] = [:]
}

/// One parked wait.
private struct CustodyWaiter: Sendable {
    /// When it may resume.
    let condition: @Sendable (CustodyState) -> Bool
    /// Its continuation.
    let continuation: CheckedContinuation<Void, Never>
}

/// The engine's path as a test switches it (backbone 4.6 `waitForConnectivity`): every engine run gets its own
/// event stream, and a switch reaches every live stream.
final class SwitchedConditions: WorkConditions {
    /// The path.
    private let path = Mutex(PathStatus.satisfied)
    /// The live streams.
    private let streams = TrackedFanOut<WorkConditionEvent>(buffering: .unbounded)

    /// A satisfied path.
    init() {}

    /// The path now.
    func current() -> WorkConditionSnapshot {
        WorkConditionSnapshot(path: path.withLock { $0 }, credentials: CredentialEpoch(1))
    }

    /// A stream of the changes from now on.
    func events() -> TrackedStream<WorkConditionEvent> {
        streams.subscribe()
    }

    /// Switches the path.
    func set(_ path: PathStatus) {
        self.path.withLock { $0 = path }
        streams.publish(.path(path))
    }
}

/// The server's upload limit as a test sets it.
struct FixedUploadLimit: UploadLimitSource {
    /// The limit.
    let limit: UploadLimit

    /// The limit.
    func uploadLimit(in txn: borrowing WriteTransaction) -> UploadLimit {
        limit
    }
}

/// The versions the test's server advertises, asked of the server at each join or knock (`GET /versions`), as the
/// owner's stored facts would hold them after a refresh: tuwunel's own list decides the parameter name of a join's
/// servers (`JoinRouting`); a failed read knows nothing.
struct ServerAskedVersions: SupportedVersionsReading {
    /// The coordinator.
    let sender: any RequestSender
    /// The account the read is made for.
    let scope: RequestScope

    /// The server's answer, or unknown when it could not be read.
    func supportedVersions() async -> Knowledge<SupportedVersions> {
        do {
            return .known(try await sender.read(GetVersions(), scope: scope, options: ReadOptions(base: SendOptions(trace: TraceID.random()))).value)
        } catch {
            return .unknown(.notYetLoaded)
        }
    }
}

/// The coordinator with every room-event `PUT` and member-list read recorded, so tests compare the bytes of each
/// attempt (C34) and count `GET /members` (C17); the recorder outlives an owner, so attempts across a kill and a
/// restart land in one log.
///
/// A `PUT` is logged when it leaves for the coordinator and counted as come back when the coordinator's call returns,
/// answered or failed (a killed owner's call ends cancelled): by then the proxy logged the request, so a test that
/// waits here (`untilPuts(atLeast:)`, `untilPut(of:)`) can read the proxy's finished log entry for it next. The waits
/// are continuation waiters (`CountWaiters`) registered with `PendingWaits`, never a poll.
final class SendRecorder: RequestSender {
    /// The coordinator.
    private let base: any RequestSender
    /// What was sent.
    private let log = Mutex(SendLog())
    /// How many `PUT`s came back, stated inside the critical section that recorded each.
    private let cameBack = CountWaiters()

    /// A recorder in front of `base`.
    init(base: any RequestSender) {
        self.base = base
    }

    /// Records a room-event `PUT`, sends it, and records that it came back.
    func send<E: Endpoint>(_ endpoint: E, scope: RequestScope, options: SendOptions) async throws(NetworkFailure) -> Received<E.Response> {
        guard let put = endpoint as? SendMessage else {
            return try await base.send(endpoint, scope: scope, options: options)
        }
        log.withLock {
            $0.puts.append(RecordedPut(transaction: put.txnId, eventType: put.eventType, body: put.content.jsonValue().encoded()))
        }
        defer { recordCameBack(put.txnId) }
        return try await base.send(endpoint, scope: scope, options: options)
    }

    /// Counts a member-list read, then reads.
    func read<E: ReadEndpoint>(_ endpoint: E, scope: RequestScope, options: ReadOptions) async throws(NetworkFailure) -> Received<E.Response> {
        if endpoint is GetMembersByRoom {
            log.withLock { $0.memberReads += 1 }
        }
        return try await base.read(endpoint, scope: scope, options: options)
    }

    /// The room-event `PUT`s attempted, in order.
    var puts: [RecordedPut] {
        log.withLock { $0.puts }
    }

    /// How many room-event `PUT`s came back from the coordinator so far, answered or failed.
    var cameBackCount: Int {
        log.withLock { $0.cameBack.count }
    }

    /// The `GET /members` reads issued.
    var memberReads: Int {
        log.withLock { $0.memberReads }
    }

    /// Returns `.reached` once at least `count` room-event `PUT`s came back from the coordinator, whatever their
    /// transactions (at once when they already did), `.cancelled` when the waiting task is cancelled first. It never
    /// ends when no further `PUT` comes, so a test waits through `SendOwner.untilPuts(atLeast:sending:_:)`, which also
    /// ends when the send needs the user or the work went idle.
    func untilPuts(atLeast count: Int) async -> CountWait {
        let cameBack = self.cameBack
        return await PendingWaits.shared.awaiting("\(count) room-event PUTs come back") { await cameBack.wait(atLeast: count) }
    }

    /// Returns `.reached` once a room-event `PUT` of `transaction` came back from the coordinator (at once when one
    /// did), `.cancelled` when the waiting task is cancelled first; each `PUT` that comes back wakes it to look.
    func untilPut(of transaction: TransactionId) async -> CountWait {
        await PendingWaits.shared.awaiting("a PUT of \(transaction.rawValue) comes back") { () async -> CountWait in
            while true {
                let reading = self.log.withLock { log in PutReading(found: log.cameBack.contains(transaction), count: log.cameBack.count) }
                if reading.found {
                    return .reached
                }
                guard await self.cameBack.wait(atLeast: reading.count + 1) == .reached else {
                    return .cancelled
                }
            }
        }
    }

    /// Records that a `PUT` of `transaction` came back and wakes the waiters it satisfies.
    private func recordCameBack(_ transaction: TransactionId) {
        let cameBack = self.cameBack
        log.withLock { log in
            log.cameBack.append(transaction)
            cameBack.update(to: log.cameBack.count)
        }
    }
}

/// The recorder's log.
private struct SendLog: Sendable {
    /// The `PUT`s, as they left.
    var puts: [RecordedPut] = []
    /// The transactions of the `PUT`s that came back, in the order they did.
    var cameBack: [TransactionId] = []
    /// The member reads.
    var memberReads = 0
}

/// What `SendRecorder.untilPut(of:)` read of the log in one look.
private struct PutReading: Sendable {
    /// Whether a `PUT` of the transaction came back.
    let found: Bool
    /// How many `PUT`s came back.
    let count: Int
}

/// One room-event `PUT` attempt.
struct RecordedPut: Sendable, Equatable {
    /// Its transaction ID.
    let transaction: TransactionId
    /// The wire type.
    let eventType: EventType
    /// The exact body bytes.
    let body: [UInt8]
}

/// Process signals nobody listens to.
struct SendQuietSignals: ProcessSignals {
    /// Drops the signal.
    func post(_ signal: FabricStore.ProcessSignal) {}

    /// No signals arrive.
    func incoming() -> TrackedStream<FabricStore.ProcessSignal> {
        .ended()
    }
}
