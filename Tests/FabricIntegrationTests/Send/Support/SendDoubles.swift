import FabricAPI
import FabricCore
import FabricE2EE
import FabricJSON
import FabricStore
import FabricSync
import FabricWork
import Foundation
import Synchronization

/// The custody mirror as a test drives it (EI 1.7): writable or unavailable (a locked keychain), and a mirror that
/// can be held behind a watermark, so a test sees when the room-event `PUT` would leave the process. Every wait
/// resumes on the matching change and returns `.cancelled` when its task is cancelled, as the runtime's does.
final class ControlledCustody: SendCustody {
    /// The state and the parked waiters.
    private let state = Mutex(CustodyState())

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

    /// Applies `update` and resumes the waiters it satisfies.
    private func change(_ update: (inout CustodyState) -> Void) {
        let resumed = state.withLock { state -> [CheckedContinuation<Void, Never>] in
            update(&state)
            let ready = state.waiters.filter { $0.value.condition(state) }
            ready.keys.forEach { state.waiters[$0] = nil }
            return ready.values.map(\.continuation)
        }
        resumed.forEach { $0.resume() }
    }

    /// Waits until `condition` holds or the task is cancelled.
    private func wait(_ condition: @escaping @Sendable (CustodyState) -> Bool) async {
        let id = UUID()
        await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                let resumeNow = state.withLock { state -> Bool in
                    if condition(state) || Task.isCancelled {
                        return true
                    }
                    state.waiters[id] = CustodyWaiter(condition: condition, continuation: continuation)
                    return false
                }
                if resumeNow {
                    continuation.resume()
                }
            }
        } onCancel: {
            let waiter = state.withLock { $0.waiters.removeValue(forKey: id) }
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

/// The homeserver's clock read from this Mac's clock, which is tuwunel's (the harness runs it locally).
struct LocalHomeserverClock: HomeserverClock {
    /// Now on the shared clock.
    func now() -> Knowledge<ServerInstant> {
        .known(ServerInstant(milliseconds: Int64(Date().timeIntervalSince1970 * 1_000)))
    }
}

/// The coordinator with every room-event `PUT` and member-list read recorded, so tests compare the bytes of each
/// attempt (C34) and count `GET /members` (C17); the recorder outlives an owner, so attempts across a kill and a
/// restart land in one log.
final class SendRecorder: RequestSender {
    /// The coordinator.
    private let base: any RequestSender
    /// What was sent.
    private let log = Mutex(SendLog())

    /// A recorder in front of `base`.
    init(base: any RequestSender) {
        self.base = base
    }

    /// Records a room-event `PUT`, then sends.
    func send<E: Endpoint>(_ endpoint: E, scope: RequestScope, options: SendOptions) async throws(NetworkFailure) -> Received<E.Response> {
        if let put = endpoint as? SendMessage {
            log.withLock {
                $0.puts.append(RecordedPut(transaction: put.txnId, eventType: put.eventType, body: put.content.jsonValue().encoded()))
            }
        }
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

    /// The `GET /members` reads issued.
    var memberReads: Int {
        log.withLock { $0.memberReads }
    }
}

/// The recorder's log.
private struct SendLog: Sendable {
    /// The `PUT`s.
    var puts: [RecordedPut] = []
    /// The member reads.
    var memberReads = 0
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
