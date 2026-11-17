import FabricAPI
import FabricCore
import FabricJSON
import FabricNet
import FabricRuntime
import FabricSync
import Foundation
import Synchronization

/// A homeserver that never sends a byte: every request waits until its task is cancelled or the yield's
/// `cancelByteLessSync` cancels it, as a black-holed long poll does. It also stands in for the coordinator's network
/// control and byte counts, recording what the runtime asked of them.
///
/// A server made with `facts: .answering` makes one exception, so the owner's server facts refresh (ES 1.2.5) can
/// finish: it answers `/versions` from its script and counts those requests, and answers the other three facts reads
/// at once that it does not serve them (`M_UNRECOGNIZED`), so they settle and no retry follows. It counts the backup version reads it holds
/// (`GET /room_keys/version`, EI 1.27), so a test can see the owner ask for one.
///
/// A server made with `upgrade: .refusing` answers the start of a guest's upgrade (EI 1.36): the first `whoami` names a
/// guest and every later one finds no path, `GET /login` offers the password flow, and every `POST /register` is
/// refused `M_FORBIDDEN` at once and counted.
///
/// It records every `/sync` request's start and end, with the role of the process that sent it, in the order they
/// happen (`syncTraffic`), so a test of several processes on one data root reads which process synced while another
/// owned and how many `/sync` requests were open at each step (backbone 2.6, 3.3). The unit's own process sends as the
/// role the server was made for; another process sends through `ProcessSender`, which names its own role. A request
/// ends when it leaves the wait, inside the critical section that takes it out, so no other request can start between
/// the end and its record.
final class SilentHomeserver: RequestSender, TransferSender, ResponseByteSource, NetworkControl {
    /// The waiting requests and the record.
    private let state = Mutex(SilentState())
    /// Woken when a request starts waiting.
    private let arrived = WakeSignal()
    /// Woken when a request stops waiting.
    private let left = WakeSignal()
    /// Woken by every `/versions` request.
    private let versionsAsked = WakeSignal()
    /// Woken by every backup version read.
    private let backupVersionAsked = WakeSignal()
    /// What the server answers to the server facts reads.
    private let facts: SilentFacts
    /// What the server answers to a guest's upgrade.
    private let upgrade: SilentUpgrade
    /// The clocks its answers are stamped on (`Received.receivedAt`).
    private let time: TimeSource
    /// The role of the unit's own process, which sends through the server itself.
    private let role: RuntimeRole

    /// A server with nothing waiting for the unit's process of `role`, answering the server facts reads as `facts` says
    /// and a guest's upgrade as `upgrade` says, stamping its answers on `time`.
    init(role: RuntimeRole, facts: SilentFacts, upgrade: SilentUpgrade, time: TimeSource) {
        self.role = role
        self.facts = facts
        self.upgrade = upgrade
        self.time = time
    }

    /// Every `/sync` request's start and end so far, in order.
    var syncTraffic: [SyncTraffic] {
        state.withLock { $0.syncTraffic }
    }

    /// Returns once at least `count` `/sync` requests of the process of `role` have started, or the calling task is
    /// cancelled.
    func waitForSyncs(from role: RuntimeRole, count: Int) async {
        while !Task.isCancelled {
            let generation = arrived.generation
            if syncTraffic.filter({ $0 == .started(role) }).count >= count {
                return
            }
            await arrived.wait(since: generation)
        }
    }

    /// The `POST /register` requests refused so far.
    var registrations: Int {
        state.withLock { $0.registrations }
    }

    /// The `/versions` requests answered so far.
    var versionRequests: Int {
        state.withLock { $0.versionRequests }
    }

    /// Returns once at least `count` `/versions` requests were answered, or the calling task is cancelled.
    func waitForVersionRequests(_ count: Int) async {
        while !Task.isCancelled {
            let generation = versionsAsked.generation
            if versionRequests >= count {
                return
            }
            await versionsAsked.wait(since: generation)
        }
    }

    /// The backup version reads (`GET /room_keys/version`) asked so far; each waits like any other request.
    var backupVersionReads: Int {
        state.withLock { $0.backupVersionReads }
    }

    /// Returns once at least `count` backup version reads were asked, or the calling task is cancelled.
    func waitForBackupVersionReads(_ count: Int) async {
        while !Task.isCancelled {
            let generation = backupVersionAsked.generation
            if backupVersionReads >= count {
                return
            }
            await backupVersionAsked.wait(since: generation)
        }
    }

    /// The requests started since the server was made.
    var started: Int {
        state.withLock { $0.started }
    }

    /// The rooms whose state was read (`GET /rooms/{roomId}/state`, DC's repair and snapshot steps), one entry per
    /// request, in the order they were sent; each waits like any other request.
    var stateReads: [RoomId] {
        state.withLock { $0.stateReads }
    }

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

    /// Answers a server facts read when the server is scripted to; waits for cancellation otherwise. The request is the
    /// unit's own process's.
    func send<E: Endpoint>(_ endpoint: E, scope: RequestScope, options: SendOptions) async throws(NetworkFailure) -> Received<E.Response> {
        try await send(endpoint, scope: scope, options: options, from: role)
    }

    /// `send` for a request of the process of `sender`.
    func send<E: Endpoint>(
        _ endpoint: E, scope: RequestScope, options: SendOptions, from sender: RuntimeRole
    ) async throws(NetworkFailure) -> Received<E.Response> {
        if endpoint is GetRoomKeysVersionCurrent {
            state.withLock { $0.backupVersionReads += 1 }
            backupVersionAsked.notify()
        }
        if let stateRead = endpoint as? GetRoomState {
            state.withLock { $0.stateReads.append(stateRead.roomId) }
        }
        if case .refusing = upgrade, let answer = try upgradeAnswer(to: endpoint, options: options) {
            return answer
        }
        guard case .answering(let first, let later) = facts, Self.isServerFact(endpoint) else {
            return try await silence(scope, request: endpoint is Sync ? .sync(sender) : .other)
        }
        guard endpoint is GetVersions else {
            throw .rejected(.unrecognized, status: 404)
        }
        let versions = state.withLock { state -> [String] in
            state.versionRequests += 1
            return state.versionRequests == 1 ? first : later
        }
        versionsAsked.notify()
        let body = Array(#"{"versions":[\#(versions.map { "\"\($0)\"" }.joined(separator: ","))]}"#.utf8)
        do throws(ResponseDecodingError) {
            let value = try E.decode(HTTPResponse(status: 200, body: .memory(body)))
            return Received(
                value: value, receivedAt: time.continuousNow, serverDate: .unknown(.notReportedByServer), trace: RequestTrace(id: options.trace, attempt: 1))
        } catch {
            throw .protocolViolation(error)
        }
    }

    /// The same as `send`.
    func read<E: ReadEndpoint>(_ endpoint: E, scope: RequestScope, options: ReadOptions) async throws(NetworkFailure) -> Received<E.Response> {
        try await send(endpoint, scope: scope, options: options.base)
    }

    /// The answer of a `.refusing` server to the upgrade's requests, or nil for any other request.
    private func upgradeAnswer<E: Endpoint>(to endpoint: E, options: SendOptions) throws(NetworkFailure) -> Received<E.Response>? {
        let body: String
        switch endpoint {
        case is GetTokenOwner:
            let first = state.withLock { state -> Bool in
                state.tokenOwnerReads += 1
                return state.tokenOwnerReads == 1
            }
            guard first else {
                throw .connectivity(.noPath)
            }
            body = #"{"user_id":"@guest42:fabric.test","device_id":"GUESTDEV","is_guest":true}"#
        case is GetLoginFlows:
            body = #"{"flows":[{"type":"m.login.password"}]}"#
        case is Register:
            state.withLock { $0.registrations += 1 }
            throw .rejected(.forbidden, status: 403)
        default:
            return nil
        }
        do throws(ResponseDecodingError) {
            let value = try E.decode(HTTPResponse(status: 200, body: .memory(Array(body.utf8))))
            return Received(
                value: value, receivedAt: time.continuousNow, serverDate: .unknown(.notReportedByServer), trace: RequestTrace(id: options.trace, attempt: 1))
        } catch {
            throw .protocolViolation(error)
        }
    }

    /// Whether `endpoint` is one of the four reads of the server facts refresh.
    private static func isServerFact<E: Endpoint>(_ endpoint: E) -> Bool {
        endpoint is GetVersions || endpoint is GetCapabilities || endpoint is GetConfigAuthed || endpoint is GetAuthMetadata
    }

    /// Waits for cancellation.
    func upload(_ request: UploadRequest, progress: TransferID) async throws(NetworkFailure) -> UploadReceipt {
        try await silence(.anonymous(try! HomeserverURL(validating: "https://silent.invalid")), request: .other)
    }

    /// Counts the download, then waits for cancellation.
    func download(_ request: DownloadRequest, into target: DownloadTarget, progress: TransferID) async throws(NetworkFailure) -> DownloadReceipt {
        state.withLock { $0.downloads += 1 }
        return try await silence(.anonymous(try! HomeserverURL(validating: "https://silent.invalid")), request: .other)
    }

    /// How many downloads have started since the server was made.
    var downloads: Int {
        state.withLock { $0.downloads }
    }

    /// Returns once at least `count` downloads have started since the server was made (a download parks before it
    /// signals, so the count is read again after every arrival).
    func waitForDownloads(_ count: Int) async {
        while downloads < count {
            let generation = arrived.generation
            if downloads >= count {
                return
            }
            await arrived.wait(since: generation)
            if Task.isCancelled {
                return
            }
        }
    }

    /// No bytes ever arrive: waits, as a tracked wait, until the request's task cancels it.
    func forwardReceivedBytes(of trace: TraceID, to receive: @Sendable (Int) -> Void) async {
        await WakeSignal().wait(since: 0)
    }

    /// A request it holds never received a byte.
    func hasResponseBytes(of trace: TraceID) async -> Bool {
        false
    }

    /// Nothing to follow.
    func follow(_ observations: TrackedStream<NetworkObservation>) async {
        for await _ in observations {}
    }

    /// Cancels every waiting request of `account`; none has a byte.
    func cancelByteLessSync(of account: AccountKey) async -> Int {
        let cancelled = state.withLock { state -> [TrackedResumer<Void, Never>] in
            let matching = state.waiting.filter { $0.value.scope == .account(account) }.sorted { $0.key < $1.key }
            for (ticket, request) in matching {
                state.waiting.removeValue(forKey: ticket)
                state.ended(request.kind)
            }
            state.cancelledByYield += matching.count
            return matching.map(\.value.resumer)
        }
        cancelled.forEach { $0.resume(returning: ()) }
        left.notify()
        return cancelled.count
    }

    /// Nothing to reset.
    func ownershipAcquired() async {}

    /// Parks until cancelled, then fails with `cancelled`. The request waits on the server, outside the tracked tasks,
    /// as a production request waits on the wire: an external wait (`silentHomeserver.request`), so a manual clock's
    /// `advance` and `settle` return while it is pending. A `/sync` (`request`) is recorded as started when it is issued
    /// and as ended in the critical section that takes it out of the wait, or finds it cancelled before it parked.
    private func silence<Value>(_ scope: RequestScope, request kind: SilentRequestKind) async throws(NetworkFailure) -> Value {
        let ticket = state.withLock { $0.issue(kind) }
        await withTaskCancellationHandler {
            await ExternalWait.wait(on: "silentHomeserver.request") { (resumer: TrackedResumer<Void, Never>) in
                let parked = state.withLock { state -> Bool in
                    guard !state.cancelled.contains(ticket) else {
                        state.ended(kind)
                        return false
                    }
                    state.waiting[ticket] = SilentRequest(scope: scope, kind: kind, resumer: resumer)
                    return true
                }
                if parked {
                    arrived.notify()
                } else {
                    resumer.resume(returning: ())
                }
            }
        } onCancel: {
            state.withLock { state -> TrackedResumer<Void, Never>? in
                state.cancelled.insert(ticket)
                guard let request = state.waiting.removeValue(forKey: ticket) else {
                    return nil
                }
                state.ended(request.kind)
                return request.resumer
            }?.resume(returning: ())
            left.notify()
        }
        throw .cancelled
    }
}

/// What a `SilentHomeserver` answers to the four server facts reads.
enum SilentFacts: Sendable {
    /// Nothing: they wait for cancellation like every other request.
    case silent
    /// `/versions` lists `first` for the first request and `later` for every one after; the other three reads are
    /// answered at once as not served (`M_UNRECOGNIZED`).
    case answering(first: [String], later: [String])
}

/// What a `SilentHomeserver` answers to a guest's upgrade.
enum SilentUpgrade: Sendable {
    /// Nothing: its requests wait for cancellation like every other request.
    case silent
    /// The first `whoami` names the guest `@guest42:fabric.test` on `GUESTDEV` and every later one finds no path (so a
    /// recovery after the attempt leaves its journal unresolved), `GET /login` offers the password flow, and
    /// `POST /register` is refused `M_FORBIDDEN` before any stage.
    case refusing
}

/// One waiting request.
private struct SilentRequest {
    /// Whose request.
    let scope: RequestScope
    /// Whether it is a `/sync`, and whose.
    let kind: SilentRequestKind
    /// How to end its wait.
    let resumer: TrackedResumer<Void, Never>
}

/// What a waiting request is, as the sync record needs it.
private enum SilentRequestKind {
    /// A `/sync` of the process of the given role.
    case sync(RuntimeRole)
    /// Any other request.
    case other
}

/// One step of the `/sync` traffic a `SilentHomeserver` saw.
enum SyncTraffic: Sendable, Equatable {
    /// The process of the given role sent a `/sync`.
    case started(RuntimeRole)
    /// A `/sync` of the process of the given role left the wait (its task was cancelled, or a yield cancelled it).
    case ended(RuntimeRole)
}

/// What a test reads from a sync record.
extension [SyncTraffic] {
    /// The most `/sync` requests open at once over the whole record.
    var mostInFlight: Int {
        var open = 0
        var most = 0
        for step in self {
            switch step {
            case .started: open += 1
            case .ended: open -= 1
            }
            most = Swift.max(most, open)
        }
        return most
    }

    /// The `/sync` requests still open after the last step.
    var openAtTheEnd: Int {
        reduce(0) { open, step in
            switch step {
            case .started: open + 1
            case .ended: open - 1
            }
        }
    }

    /// The role of the process behind each `/sync` start, in order.
    var senders: [RuntimeRole] {
        compactMap { step in
            guard case .started(let role) = step else {
                return nil
            }
            return role
        }
    }
}

/// The unit's server as another process of the unit reaches it: every request is that process's (`RuntimeUnit.otherProcess`).
struct ProcessSender: RequestSender {
    /// The unit's server.
    let server: SilentHomeserver
    /// The role of the process sending.
    let role: RuntimeRole

    /// Sends through the server as the process of `role`.
    func send<E: Endpoint>(_ endpoint: E, scope: RequestScope, options: SendOptions) async throws(NetworkFailure) -> Received<E.Response> {
        try await server.send(endpoint, scope: scope, options: options, from: role)
    }

    /// The same as `send`.
    func read<E: ReadEndpoint>(_ endpoint: E, scope: RequestScope, options: ReadOptions) async throws(NetworkFailure) -> Received<E.Response> {
        try await server.send(endpoint, scope: scope, options: options.base, from: role)
    }
}

/// The mutable part of a `SilentHomeserver`.
private struct SilentState {
    /// Waiting requests by ticket.
    var waiting: [Int: SilentRequest] = [:]
    /// Tickets cancelled before they parked.
    var cancelled: Set<Int> = []
    /// Requests started so far.
    var started = 0
    /// Downloads started so far.
    var downloads = 0
    /// Requests the yields cancelled.
    var cancelledByYield = 0
    /// `/versions` requests answered.
    var versionRequests = 0
    /// Backup version reads asked.
    var backupVersionReads = 0
    /// `POST /register` requests refused.
    var registrations = 0
    /// `whoami` requests answered or refused.
    var tokenOwnerReads = 0
    /// Every `/sync` start and end, in order.
    var syncTraffic: [SyncTraffic] = []
    /// The room of every state read, in order.
    var stateReads: [RoomId] = []

    /// A fresh ticket for a starting request of `kind`, a `/sync` recorded as started.
    mutating func issue(_ kind: SilentRequestKind) -> Int {
        started += 1
        if case .sync(let role) = kind {
            syncTraffic.append(.started(role))
        }
        return started
    }

    /// Records the end of a request of `kind` when it is a `/sync`.
    mutating func ended(_ kind: SilentRequestKind) {
        if case .sync(let role) = kind {
            syncTraffic.append(.ended(role))
        }
    }
}
