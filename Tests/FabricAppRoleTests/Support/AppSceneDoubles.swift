import AppKit
import FabricAPI
import FabricAccount
import FabricAppRole
import FabricCallMedia
import FabricCore
import FabricJSON
import FabricNet
import FabricNotify
import FabricPlatform
import FabricPresentation
import FabricProtocol
import FabricRuntime
import FabricUI
import FabricVoIP
import QuartzCore
import Foundation
import Synchronization

/// A Keychain in memory: the sealing items the scene places, read and written by `KeyCustodian` as the system Keychain
/// would be, so no test touches the login keychain. A test can hold the reads of one item (`holdReads(of:)`), as a
/// Keychain that answers late under load or behind its dialog does, and let them answer when it chooses.
final class MemoryKeychain: KeychainBackend {
    /// The items.
    private let items = Mutex<[KeychainItemName: [UInt8]]>([:])
    /// The items whose reads wait for `openReads(of:)`.
    private let heldReads = Mutex<Set<KeychainItemName>>([])
    /// Where held reads wait.
    private let readsOpened = NSCondition()

    /// An empty keychain.
    init() {}

    /// Writes an item as login leaves it.
    func place(_ item: KeychainItemName, bytes: [UInt8]) {
        items.withLock { $0[item] = bytes }
    }

    /// Holds every later read of `item` on its calling thread until `openReads(of:)`.
    func holdReads(of item: KeychainItemName) {
        readsOpened.lock()
        _ = heldReads.withLock { $0.insert(item) }
        readsOpened.unlock()
    }

    /// Lets the held and later reads of `item` answer.
    func openReads(of item: KeychainItemName) {
        readsOpened.lock()
        _ = heldReads.withLock { $0.remove(item) }
        readsOpened.broadcast()
        readsOpened.unlock()
    }

    /// Reads, after waiting while the item's reads are held.
    func read(_ item: KeychainItemName) -> KeychainRead {
        readsOpened.lock()
        while heldReads.withLock({ $0.contains(item) }) {
            readsOpened.wait()
        }
        readsOpened.unlock()
        return items.withLock { items in items[item].map { .found(SecretBytes($0)) } ?? .failed(.itemNotFound) }
    }

    /// Adds without replacing.
    func add(_ item: KeychainItemName, value: SecretBytes) -> KeychainStatus {
        items.withLock { items in
            guard items[item] == nil else {
                return .duplicateItem
            }
            items[item] = value.withSecretBytes { $0 }
            return .success
        }
    }

    /// Replaces an existing item.
    func update(_ item: KeychainItemName, value: SecretBytes) -> KeychainStatus {
        items.withLock { items in
            guard items[item] != nil else {
                return .itemNotFound
            }
            items[item] = value.withSecretBytes { $0 }
            return .success
        }
    }

    /// Deletes.
    func delete(_ item: KeychainItemName) -> KeychainStatus {
        items.withLock { items in items.removeValue(forKey: item) == nil ? .itemNotFound : .success }
    }
}

/// The wire with no network: it counts every request the coordinator starts and fails each as not connected, so a test
/// can say exactly when the first request left (C83: none before the first frame). A test that needs a homeserver's
/// answer scripts it per method and path (`answer(_:_:status:body:)`, or `answerOnce` for the next request only);
/// every other request still fails. A test can also
/// lose the answers of the next requests to a path (`loseAnswers(_:_:times:)`): the request left and its connection
/// dropped, so its outcome is unknown, as a lost response is.
///
/// The first unscripted request to a method and path at an instant of the scene's clock fails at once; a later one to
/// the same method and path at the same instant is parked until the scene comes to rest (`failParked()`) or the clock
/// moves (the next request after a move fails the parked ones first), and either lets the next one fail at once again.
/// So a component that tries again at once after a failure (an intent step under a path the scene never reports
/// unsatisfied) makes one or two attempts per rest or clock step instead of a loop that never lets the scene rest, while
/// a request made once (a TURN fetch before a call) still fails before its caller goes on. A parked request waits on the
/// same external wait as any exchange (`net.exchange`), which the scene counts as rest, and a cancelled one ends
/// cancelled.
final class CountingTransport: HTTPTransport {
    /// The requests started, in order.
    private let started = Mutex<[StartedRequest]>([])
    /// Woken by each start and by each answer handed to the process: the scene's wake, so `settle` sees the wire.
    private let arrived: WakeSignal
    /// Answers decided but not yet handed to the process (they leave on another thread after `start` returns).
    private let pending = Mutex(0)
    /// The scripted answers, by method and path.
    private let answers = Mutex<[String: ScriptedAnswer]>([:])
    /// Answers that replace the scripted ones once a request of their trigger starts, by the trigger's method and path.
    private let deferred = Mutex<[String: [DeferredAnswer]]>([:])
    /// The scripted answers by method and path prefix, for paths that end in a value the test does not know (the
    /// transaction ID a producer generates); an exact answer wins.
    private let prefixAnswers = Mutex<[String: ScriptedAnswer]>([:])
    /// How many more answers to each method and path are lost.
    private let losses = Mutex<[String: Int]>([:])
    /// Answers for the next requests to a method and path, oldest first, each used once before the standing answer.
    private let queued = Mutex<[String: [ScriptedAnswer]]>([:])
    /// The unscripted requests not yet failed, by ticket, in arrival order.
    private let parked = Mutex(ParkedRequests())
    /// The methods and paths whose unscripted request failed at once since the scene last failed the parked ones, and
    /// the clock's reading then.
    private let failedAtOnce = Mutex(ImmediateFailures())
    /// The scene's clock, read as the time since its start.
    private let clock: @Sendable () -> Duration

    /// Answers every later `method` request to `path` with `status` and the JSON text `body`.
    func answer(_ method: HTTPMethod, _ path: String, status: Int, body: String) {
        answers.withLock { $0["\(method) \(path)"] = ScriptedAnswer(status: status, body: Array(body.utf8)) }
    }

    /// Answers every `method` request to `path` with `status` and `body` from the moment the first `trigger` request to
    /// `triggerPath` starts, before that request is answered: the server's state after a write the test waits for (the
    /// read-back and the sync echo of a `PUT`), without a race between the write and the test changing the script.
    func answer(_ method: HTTPMethod, _ path: String, status: Int, body: String, onceStarted trigger: HTTPMethod, _ triggerPath: String) {
        let answer = DeferredAnswer(key: "\(method) \(path)", answer: ScriptedAnswer(status: status, body: Array(body.utf8)))
        deferred.withLock { $0["\(trigger) \(triggerPath)", default: []].append(answer) }
    }

    /// Answers the next `method` request to `path` with `status` and the JSON text `body`, once, before the standing
    /// answer: a server whose first answer differs from its later ones (a challenge, then success). Several calls
    /// answer the next requests in the order they were made.
    func answerOnce(_ method: HTTPMethod, _ path: String, status: Int, body: String) {
        queued.withLock { $0["\(method) \(path)", default: []].append(ScriptedAnswer(status: status, body: Array(body.utf8))) }
    }

    /// Answers every later `method` request whose path starts with `prefix` with `status` and the JSON text `body`.
    func answer(_ method: HTTPMethod, pathPrefix prefix: String, status: Int, body: String) {
        prefixAnswers.withLock { $0["\(method) \(prefix)"] = ScriptedAnswer(status: status, body: Array(body.utf8)) }
    }

    /// The `method` requests whose path starts with `prefix`, by path, in order.
    func paths(_ method: HTTPMethod, prefix: String) -> [String] {
        started.withLock { $0.filter { $0.method == method && $0.path.hasPrefix(prefix) }.map(\.path) }
    }

    /// Loses the answers of the next `times` `method` requests to `path`: they leave and their connection drops.
    func loseAnswers(_ method: HTTPMethod, _ path: String, times: Int) {
        losses.withLock { $0["\(method) \(path)"] = times }
    }

    /// A wire that has seen nothing, waking `wake` at each start and each answer it hands over, its unscripted requests
    /// parked per reading of `clock` (a clock that never moves unless none is given).
    init(wake: WakeSignal = WakeSignal(), clock: @escaping @Sendable () -> Duration = { .zero }) {
        arrived = wake
        self.clock = clock
    }

    /// The answers decided but not yet handed to the process: while one is on its way the scene is not at rest.
    var answersInFlight: Int {
        pending.withLock { $0 }
    }

    /// The number of requests started.
    var count: Int {
        started.withLock { $0.count }
    }

    /// The URL paths of the requests started, in order.
    var paths: [String] {
        started.withLock { $0.map(\.path) }
    }

    /// The absolute URLs of the requests started, in order, so a test can say which host and port a request went to.
    var urls: [String] {
        started.withLock { $0.map(\.url) }
    }

    /// The number of `method` requests to `path` started.
    func count(_ method: HTTPMethod, _ path: String) -> Int {
        started.withLock { $0.filter { $0.method == method && $0.path == path }.count }
    }

    /// The `method` requests to `path` started, in order, with their query, credential and body, so a test can say
    /// what a request asked for, what it sent and whose credential carried it.
    func requests(_ method: HTTPMethod, _ path: String) -> [SeenRequest] {
        started.withLock { $0.filter { $0.method == method && $0.path == path }.map(\.seen) }
    }

    /// The `method` requests started whose path begins with `prefix`, in order: for paths that end in an identifier
    /// the client makes up, such as a transaction ID.
    func requests(_ method: HTTPMethod, under prefix: String) -> [SeenRequest] {
        started.withLock { $0.filter { $0.method == method && $0.path.hasPrefix(prefix) }.map(\.seen) }
    }

    /// Counts the request and answers it as scripted, or fails it as not connected, after the call returns.
    func start(_ request: TransportRequest, observer: any TransportObserver) -> any TransportHandle {
        let path = request.url.path(percentEncoded: false)
        let query = URLComponents(url: request.url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let body: [UInt8] =
            switch request.body {
            case .bytes(let bytes): bytes
            case .file(let file): (try? Data(contentsOf: file.url)).map(Array.init) ?? []
            case .none: []
            }
        let seen = SeenRequest(query: query, authorization: request.authorization, body: body)
        let released = deferred.withLock { $0.removeValue(forKey: "\(request.method) \(path)") } ?? []
        answers.withLock { answers in
            for item in released {
                answers[item.key] = item.answer
            }
        }
        started.withLock { $0.append(StartedRequest(method: request.method, url: request.url.absoluteString, path: path, seen: seen)) }
        arrived.notify()
        let key = "\(request.method) \(path)"
        let lost = losses.withLock { losses in
            guard let left = losses[key], left > 0 else {
                return false
            }
            losses[key] = left - 1
            return true
        }
        let once = queued.withLock { queued -> ScriptedAnswer? in
            guard var next = queued[key], !next.isEmpty else {
                return nil
            }
            let answer = next.removeFirst()
            queued[key] = next
            return answer
        }
        let answer = once ?? answers.withLock { $0[key] } ?? prefixAnswers.withLock { answers in
            answers.first { prefix, _ in key.hasPrefix(prefix) }?.value
        }
        let reading = clock()
        if failedAtOnce.withLock({ $0.moved(to: reading) }) {
            let observers = parked.withLock { $0.takeAll() }
            if !observers.isEmpty {
                pending.withLock { $0 += 1 }
                DispatchQueue.global().async { [self] in
                    for observer in observers {
                        observer.transportFinished(.failed(.notConnectedToInternet, .notStarted))
                    }
                    pending.withLock { $0 -= 1 }
                    arrived.notify()
                }
            }
        }
        if !lost, answer == nil, !failedAtOnce.withLock({ $0.firstFailure(of: key, at: reading) }) {
            let ticket = parked.withLock { $0.park(observer) }
            arrived.notify()
            return ParkedHandle { [self] in
                guard let observer = parked.withLock({ $0.take(ticket) }) else {
                    return
                }
                observer.transportFinished(.cancelled(.notStarted))
                arrived.notify()
            }
        }
        pending.withLock { $0 += 1 }
        DispatchQueue.global().async { [self] in
            defer {
                pending.withLock { $0 -= 1 }
                arrived.notify()
            }
            guard !lost else {
                observer.transportFinished(.failed(.networkConnectionLost, .started))
                return
            }
            guard let answer else {
                observer.transportFinished(.failed(.notConnectedToInternet, .notStarted))
                return
            }
            observer.transportReceivedHead()
            observer.transportReceived(byteCount: answer.body.count)
            let headers = ResponseHeaders(fields: [ResponseHeaders.Field(name: "Content-Type", value: "application/json")])
            observer.transportFinished(.response(TransportResponse(status: answer.status, headers: headers, body: .memory(answer.body))))
        }
        return InertHandle()
    }

    /// Nothing is open.
    func flushConnections() async {}

    /// Forgets every scripted answer, loss and deferred answer: from now on every request is unscripted, as the scene
    /// makes it when it quits, so a loop the quit has not stopped yet (a sync that a scripted answer would answer at
    /// once, again and again) is held like any repeated unscripted request and the teardown's deadlines can pass.
    func forgetScripts() {
        answers.withLock { $0.removeAll() }
        deferred.withLock { $0.removeAll() }
        prefixAnswers.withLock { $0.removeAll() }
        losses.withLock { $0.removeAll() }
        queued.withLock { $0.removeAll() }
    }

    /// The number of unscripted requests parked now.
    var parkedCount: Int {
        parked.withLock { $0.count }
    }

    /// Fails every parked request as not connected, in arrival order, before returning; the number failed.
    @discardableResult
    func failParked() -> Int {
        failedAtOnce.withLock { $0.reset() }
        let observers = parked.withLock { $0.takeAll() }
        for observer in observers {
            observer.transportFinished(.failed(.notConnectedToInternet, .notStarted))
        }
        if !observers.isEmpty {
            arrived.notify()
        }
        return observers.count
    }

    /// The first request that is not a `GET` and whose path starts with `prefix`, once one starts; `nil` when the calling
    /// task is cancelled first. A test that expects one write waits for it here and checks its path and body, so a write
    /// to the wrong place fails at once instead of the test waiting for an echo that never comes.
    func firstWrite(under prefix: String) async -> StartedWrite? {
        while !Task.isCancelled {
            let generation = arrived.generation
            let found = started.withLock { started in
                started.first { $0.method != .get && $0.path.hasPrefix(prefix) }.map { StartedWrite(method: $0.method, path: $0.path, seen: $0.seen) }
            }
            if let found {
                return found
            }
            await arrived.wait(since: generation)
        }
        return nil
    }

    /// Returns once at least `requests` `method` requests whose path starts with `prefix` started, or when the calling
    /// task is cancelled: a test waits for the request a component makes rather than for time to pass.
    func waitForRequests(_ requests: Int, _ method: HTTPMethod, prefix: String) async {
        while !Task.isCancelled {
            let generation = arrived.generation
            if paths(method, prefix: prefix).count >= requests {
                return
            }
            await arrived.wait(since: generation)
        }
    }

    /// Returns once at least `requests` requests started, or when the calling task is cancelled.
    func waitForRequests(_ requests: Int) async {
        while count < requests, !Task.isCancelled {
            let generation = arrived.generation
            if count >= requests {
                return
            }
            await arrived.wait(since: generation)
        }
    }
}

/// One request the wire saw start.
private struct StartedRequest: Sendable {
    /// Its method.
    let method: HTTPMethod
    /// Its absolute URL as sent.
    let url: String
    /// Its URL path, without the query.
    let path: String
    /// What a test may read of it.
    let seen: SeenRequest
}

/// What a test reads of one request the wire saw start: the query it asked with, the credential that carried it and
/// its body.
struct SeenRequest: Sendable {
    /// Its query items, in order.
    let query: [URLQueryItem]
    /// Its credential: the signed-in account's bearer token when an account's sender sent it.
    let authorization: RequestAuthorization
    /// Its body bytes, read from the file when it streams one (an upload); empty for a request without a body.
    let body: [UInt8]

    /// Its body as JSON, `nil` when it is not JSON.
    var json: JSONValue? {
        try? JSONDocument.parse(body).root.value()
    }

    /// The value of the query item `name`; `nil` when the request has no such item or it has no value.
    func query(_ name: String) -> String? {
        query.first { $0.name == name }?.value
    }
}

/// A write request the wire saw start (`CountingTransport.firstWrite(under:)`).
struct StartedWrite: Sendable {
    /// Its method.
    let method: HTTPMethod
    /// Its URL path, without the query.
    let path: String
    /// What a test may read of it.
    let seen: SeenRequest
}

/// A scripted answer that takes effect once its trigger request starts.
private struct DeferredAnswer: Sendable {
    /// The method and path it answers.
    let key: String
    /// The answer.
    let answer: ScriptedAnswer
}

/// One scripted answer of the wire.
private struct ScriptedAnswer: Sendable {
    /// The HTTP status.
    let status: Int
    /// The body bytes.
    let body: [UInt8]
}

/// The handle of a request that already failed.
private struct InertHandle: TransportHandle {
    /// Nothing to cancel.
    func cancel() {}
}

/// The handle of a parked request: cancelling ends it cancelled unless it was failed already.
private struct ParkedHandle: TransportHandle {
    /// Ends the parked request.
    let end: @Sendable () -> Void

    /// Ends the parked request cancelled.
    func cancel() {
        end()
    }
}

/// The methods and paths whose unscripted request a counting wire failed at once, and the clock reading they belong to.
private struct ImmediateFailures {
    /// The methods and paths failed at once.
    private var keys: Set<String> = []
    /// The clock reading of the last request.
    private var reading = Duration.zero

    /// Records `reading`; whether the clock moved since the last request.
    mutating func moved(to now: Duration) -> Bool {
        defer { reading = now }
        return now != reading
    }

    /// Records a failure at once of `key` at `now`; whether it is the first since the last reset.
    mutating func firstFailure(of key: String, at now: Duration) -> Bool {
        reading = now
        return keys.insert(key).inserted
    }

    /// Lets every method and path fail at once again.
    mutating func reset() {
        keys.removeAll()
    }
}

/// The unscripted requests a counting wire holds until the scene rests, by ticket.
private struct ParkedRequests {
    /// The observers by ticket.
    private var observers: [Int: any TransportObserver] = [:]
    /// The tickets in arrival order.
    private var order: [Int] = []
    /// The last ticket issued.
    private var lastTicket = 0

    /// How many are parked.
    var count: Int {
        observers.count
    }

    /// Parks `observer`; its ticket.
    mutating func park(_ observer: any TransportObserver) -> Int {
        lastTicket += 1
        observers[lastTicket] = observer
        order.append(lastTicket)
        return lastTicket
    }

    /// Removes and returns the observer of `ticket`, if it is still parked.
    mutating func take(_ ticket: Int) -> (any TransportObserver)? {
        order.removeAll { $0 == ticket }
        return observers.removeValue(forKey: ticket)
    }

    /// Removes and returns every parked observer, in arrival order.
    mutating func takeAll() -> [any TransportObserver] {
        let taken = order.compactMap { observers[$0] }
        observers = [:]
        order = []
        return taken
    }
}

/// A presenter with permission that delivers nothing and counts its adds.
actor QuietPresenter: NotificationPresenter {
    /// The number of adds.
    private(set) var adds = 0

    /// No adds yet.
    init() {}

    /// Authorized.
    func authorization() async -> PresenterAuthorization {
        .authorized
    }

    /// Already authorized; never shows a prompt.
    func requestAuthorization() async -> AuthorizationRequestOutcome {
        .granted
    }

    /// Nothing delivered.
    func delivered() async throws(PresenterFailure) -> [DeliveredNotification] {
        []
    }

    /// Counts the add.
    func add(_ request: PresenterRequest) async throws(PresenterFailure) {
        adds += 1
    }

    /// Nothing to remove.
    func remove(_ identifiers: [NotificationIdentifier]) async {}
}

/// This Mac, with fixed answers.
struct FixedHost: HostIdentitySource {
    /// A fixed host UUID.
    func hostUUID() throws(HostIdentityError) -> HostUUID {
        try HostUUID(bytes: Array(repeating: 0x12, count: 16))
    }

    /// A fixed boot session.
    func bootSession() throws(HostIdentityError) -> BootSessionUUID {
        try BootSessionUUID(bytes: Array(repeating: 0x21, count: 16))
    }
}

/// Input happened a second ago, always.
struct RecentInput: InputIdleSource {
    /// One second.
    func idleNow() -> Duration {
        .seconds(1)
    }
}

/// The milestones of one launch, in order.
final class RecordedMilestones: LaunchRecording {
    /// The milestones.
    private let recorded = Mutex<[LaunchMilestone]>([])
    /// Woken by each milestone: the scene's wake, so `settle` sees milestones.
    private let added: WakeSignal

    /// Nothing recorded, waking `wake` at each milestone.
    init(wake: WakeSignal = WakeSignal()) {
        added = wake
    }

    /// The milestones so far.
    var milestones: [LaunchMilestone] {
        recorded.withLock { $0 }
    }

    /// Called with each milestone as it is recorded, before any waiter wakes.
    private let observer = Mutex<(@Sendable (LaunchMilestone) -> Void)?>(nil)

    /// Calls `body` with each later milestone as it is recorded (the scene's request counts at milestones).
    func observe(_ body: @escaping @Sendable (LaunchMilestone) -> Void) {
        observer.withLock { $0 = body }
    }

    /// Records one milestone.
    func record(_ milestone: LaunchMilestone) {
        observer.withLock { $0 }?(milestone)
        recorded.withLock { $0.append(milestone) }
        added.notify()
    }

    /// The index of the first milestone of `kind`, if any.
    func index(of kind: String) -> Int? {
        milestones.firstIndex { $0.kind == kind }
    }

    /// Returns once a milestone of `kind` was recorded, or when the calling task is cancelled.
    func waitFor(_ kind: String) async {
        while index(of: kind) == nil, !Task.isCancelled {
            let generation = added.generation
            if index(of: kind) != nil {
                return
            }
            await added.wait(since: generation)
        }
    }
}

/// Records the queue's requests to bring the app forward.
@MainActor
final class RecordedActivations: ApplicationActivating {
    /// The number of requests.
    private(set) var count = 0

    /// None yet.
    init() {}

    /// Counts the request.
    func activateForDestination() {
        count += 1
    }
}

/// An exporter that writes one line per export into the chosen file and remembers the destinations.
final class RecordedExports: LogExporting {
    /// The destinations written.
    private let written = Mutex<[URL]>([])

    /// None yet.
    init() {}

    /// The destinations written so far.
    var destinations: [URL] {
        written.withLock { $0 }
    }

    /// Writes one line to `destination`.
    func export(to destination: URL) async -> LogExportOutcome {
        do {
            try Data("exported\n".utf8).write(to: destination)
        } catch {
            return .failed(.destinationUnwritable)
        }
        written.withLock { $0.append(destination) }
        return .written(LogExportSummary(scope: .thisProcess, entries: 1))
    }
}

/// A save panel that always chooses one file of the test's scratch folder.
struct ChosenFile: FileChoosing {
    /// The file.
    let url: URL

    /// The file.
    func chooseExportDestination(suggestedName: String) -> URL? {
        url
    }

    /// Nothing to import.
    func chooseImportSource() -> URL? {
        nil
    }
}

/// Frame sources the test drives by hand, one per window, standing in for the display link.
@MainActor
final class HandFrames: FrameSourceMaking {
    /// The sources made, in order.
    private(set) var sources: [HandFrameSource] = []
    /// Woken whenever a source is asked for refreshes: the scene's wake.
    private let wake: WakeSignal

    /// None yet; a source asked for refreshes wakes `wake`.
    init(wake: WakeSignal = WakeSignal()) {
        self.wake = wake
    }

    /// A hand-driven source for `view`'s window.
    func makeSource(for view: NSView) -> any FrameSource {
        let source = HandFrameSource(wake: wake)
        sources.append(source)
        return source
    }

    /// Runs a refresh of the newest window's source each time the scheduler asks for one until `done` holds after one;
    /// it waits on the scheduler's resume signal between frames, so it ends on events only.
    func refreshAsRequested(until done: () -> Bool) async {
        guard let source = sources.last else {
            return
        }
        await source.refreshAsRequested(until: done)
    }
}

/// A frame source the test drives by hand: the scheduler resumes it when a client asks for a frame and pauses it when
/// none waits, and the test runs one refresh at a time, so frames are counted rather than timed.
@MainActor
final class HandFrameSource: FrameSource {
    /// The scheduler's refresh handler.
    private var handler: (@MainActor () -> Void)?
    /// Whether the scheduler wants refreshes.
    private(set) var running = false
    /// Tests waiting for the source to be resumed.
    private var waiters: [CheckedContinuation<Void, Never>] = []
    /// Refreshes run.
    private(set) var refreshes = 0
    /// Woken when the scheduler asks for refreshes.
    private let wake: WakeSignal

    /// A paused source that wakes `wake` when the scheduler resumes it.
    init(wake: WakeSignal = WakeSignal()) {
        self.wake = wake
    }

    /// Keeps the scheduler's handler.
    func connect(_ handler: @escaping @MainActor () -> Void) {
        self.handler = handler
    }

    /// The scheduler wants refreshes: wakes waiting tests.
    func resume() {
        running = true
        wake.notify()
        let waiting = waiters
        waiters.removeAll()
        waiting.forEach { $0.resume() }
    }

    /// The scheduler wants no refresh.
    func pause() {
        running = false
    }

    /// One refresh.
    func refresh() {
        refreshes += 1
        handler?()
    }

    /// Runs one refresh each time the scheduler asks for one until `done` holds, or the test is cancelled. Between
    /// frames it suspends on the scheduler's resume signal (a real request) and never yields in a loop, so the wait ends
    /// on the frames the window's clients asked for, not on how often other work got to run.
    func refreshAsRequested(until done: () -> Bool) async {
        while !done(), !Task.isCancelled {
            await untilRunning()
            refresh()
        }
    }

    /// Suspends until the scheduler wants a refresh (at once when it does) or the test is cancelled.
    private func untilRunning() async {
        guard !running, !Task.isCancelled else {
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
        waiting.forEach { $0.resume() }
    }
}

/// The system browser sheet as a test scripts it: each session the sign-in opens is recorded and ends with the
/// callback URL the test hands it, or never, so OAuth and single sign-on run without a browser.
final class ScriptedBrowser: WebAuthSessionStarting {
    /// The sessions started, in order.
    private(set) var requests: [WebAuthRequest] = []
    /// The end handler of the session started last, until it ends.
    private var ending: (@MainActor (WebAuthSessionEnd) -> Void)?

    /// A browser with no session.
    init() {}

    /// Records the session; it ends when the test calls `end(_:)`.
    func start(_ request: WebAuthRequest, ended: @escaping @MainActor (WebAuthSessionEnd) -> Void) -> Bool {
        requests.append(request)
        ending = ended
        return true
    }

    /// Forgets the session without ending it.
    func cancel() {
        ending = nil
    }

    /// Ends the session started last as `end`.
    func end(_ end: WebAuthSessionEnd) {
        let ended = ending
        ending = nil
        ended?(end)
    }
}

/// The questions of the window's commands as a test answers them: each answer is set before the command runs, and every
/// question asked is recorded, so a command's effect is checked without a sheet.
final class ScriptedPrompts: WindowPrompting {
    /// The answer to confirmations.
    var confirmation = PromptAnswer.confirmed
    /// The answer to the reaction choice.
    var reaction = ReactionChoice.cancelled
    /// The answer to the person prompt.
    var person = PersonAnswer.cancelled
    /// The confirmations asked, in order.
    private(set) var confirmations: [Confirmation] = []
    /// The reaction lists offered, in order.
    private(set) var reactionChoices: [[String]] = []
    /// How often the person prompt was shown.
    private(set) var personPrompts = 0
    /// The messages the window told the user, in order.
    private(set) var informations: [String] = []

    /// Prompts answering cancel to everything until told otherwise.
    init() {}

    /// Records the question and answers it.
    func confirm(_ question: Confirmation, on window: NSWindow?, answer: @escaping @MainActor (PromptAnswer) -> Void) {
        confirmations.append(question)
        answer(confirmation)
    }

    /// Records the offer and answers it.
    func chooseReaction(from choices: [String], on window: NSWindow?, answer: @escaping @MainActor (ReactionChoice) -> Void) {
        reactionChoices.append(choices)
        answer(reaction)
    }

    /// Records the prompt and answers it.
    func askForPerson(on window: NSWindow?, answer: @escaping @MainActor (PersonAnswer) -> Void) {
        personPrompts += 1
        answer(person)
    }

    /// Records the message.
    func inform(_ message: String, on window: NSWindow?) {
        informations.append(message)
    }
}

/// The call media of the scene: an engine that answers at once and records the media sessions it prepared, and no
/// pictures, so calls run through the production registry, signalling and surfaces without WebRTC or a device.
final class ScriptedCallMedia: CallMediaMaking {
    /// The engine.
    let engine = ScriptedCallEngine()
    /// The screens and windows picked, the same for every account's calls as the engine's picked content is.
    let screens = PickedScreens()

    /// Media with no session yet.
    init() {}

    /// The engine, no pictures, and the screens a test picked.
    func media() -> CallMediaParts {
        CallMediaParts(engine: engine, surfaces: NoCallPictures(), screens: screens)
    }
}

/// Screens picked in a test: selections are registered by ID, never through a real `SCContentSharingPicker`.
final class PickedScreens: ScreenContentChoices {
    /// The selections registered and not forgotten.
    private(set) var held: Set<ScreenShareSelection> = []

    /// None picked.
    init() {}

    /// Records the selection a test picked.
    func pick(_ selection: ScreenShareSelection) {
        held.insert(selection)
    }

    /// Registers `content` under a new selection.
    func register(_ content: PickedScreenContent) -> ScreenShareSelection {
        let selection = ScreenShareSelection(contentID: "picked-\(held.count + 1)")
        held.insert(selection)
        return selection
    }

    /// Forgets the selection.
    func forget(_ selection: ScreenShareSelection) {
        held.remove(selection)
    }

    /// Whether the selection is held.
    func holds(_ selection: ScreenShareSelection) -> Bool {
        held.contains(selection)
    }
}

/// A media engine that answers at once and records the sessions it prepared and ended.
final class ScriptedCallEngine: CallMediaEngine {
    /// Sessions prepared and ended.
    private let state = Mutex(ScriptedEngineRecord())

    /// The sessions prepared, in order.
    var prepared: [MediaSessionID] {
        state.withLock { $0.prepared }
    }

    /// The capture plans of the prepared sessions, in order.
    var plans: [CapturePlan] {
        state.withLock { $0.plans }
    }

    /// The screens shared again in a call placed by sharing, in order.
    var shares: [ScriptedScreenShare] {
        state.withLock { $0.shares }
    }

    /// The holds and resumes asked for, in order.
    var holds: [HoldChange] {
        state.withLock { $0.holds }
    }

    /// The videos asked to be added during a call, in order, refused ones included.
    var addedVideos: [AddedVideo] {
        state.withLock { $0.addedVideos }
    }

    /// Creates a session.
    func prepare(_ request: MediaSessionRequest) async throws(CallMediaFailure) -> MediaSessionID {
        state.withLock { state in
            let session = MediaSessionID(UInt64(state.prepared.count + 1))
            state.prepared.append(session)
            state.plans.append(request.capture)
            return session
        }
    }

    /// An offer with one audio section.
    func makeOffer(_ session: MediaSessionID, _ restart: IceRestart) async throws(CallMediaFailure) -> SignallingPayload<SessionDescription> {
        SignallingPayload(SessionDescription(type: .offer, sdp: Self.sdp))
    }

    /// An answer with one audio section.
    func answer(_ session: MediaSessionID, _ offer: SignallingPayload<SessionDescription>) async throws(CallMediaFailure)
        -> SignallingPayload<SessionDescription>
    {
        SignallingPayload(SessionDescription(type: .answer, sdp: Self.sdp))
    }

    /// Accepts any answer.
    func accept(_ session: MediaSessionID, _ answer: SignallingPayload<SessionDescription>) async throws(CallMediaFailure) {}

    /// Ignores remote candidates.
    func addRemote(_ session: MediaSessionID, _ candidates: SignallingPayload<[IceCandidate]>) async {}

    /// Records the hold or resume; there are no tracks to replace.
    func setHold(_ session: MediaSessionID, _ change: HoldChange) async {
        state.withLock { $0.holds.append(change) }
    }

    /// Records the video asked for. A camera is added at once; a screen is refused as `noDevice(.screen)`, since this
    /// engine holds no picked content, as the real engine refuses a selection it holds none for.
    func addVideo(_ session: MediaSessionID, _ video: AddedVideo) async throws(CallMediaFailure) {
        state.withLock { $0.addedVideos.append(video) }
        if case .screen = video.source {
            throw .noDevice(.screen)
        }
    }

    /// Removes nothing.
    func removeVideo(_ session: MediaSessionID, _ stream: MediaStreamID) async {}

    /// Rolls nothing back.
    func rollback(_ session: MediaSessionID) async {}

    /// Ignores mute changes.
    func setMute(_ session: MediaSessionID, _ track: LocalTrackKind, _ state: MuteState) async {}

    /// Ignores stream descriptions.
    func describeRemoteStreams(_ session: MediaSessionID, _ description: RemoteStreamDescription) async {}

    /// Records the screen shared again; capture is never started.
    func shareScreen(_ session: MediaSessionID, _ selection: ScreenShareSelection) async throws(CallMediaFailure) {
        state.withLock { $0.shares.append(ScriptedScreenShare(session: session, selection: selection)) }
    }

    /// A stream that ends at once.
    func events(_ session: MediaSessionID) -> TrackedStream<CallMediaEvent> {
        let events = TrackedStream<CallMediaEvent>.makeStream()
        events.continuation.finish()
        return events.stream
    }

    /// Records the end.
    func end(_ session: MediaSessionID) async {
        state.withLock { $0.ended.append(session) }
    }

    /// An SDP with one audio section.
    static let sdp = "v=0\r\no=- 1 1 IN IP4 127.0.0.1\r\ns=-\r\nt=0 0\r\nm=audio 9 UDP/TLS/RTP/SAVPF 111\r\nc=IN IP4 0.0.0.0\r\n"
}

/// What the scripted engine recorded.
private struct ScriptedEngineRecord: Sendable {
    /// Sessions prepared, in order.
    var prepared: [MediaSessionID] = []
    /// Their capture plans.
    var plans: [CapturePlan] = []
    /// Sessions ended, in order.
    var ended: [MediaSessionID] = []
    /// Screens shared again, in order.
    var shares: [ScriptedScreenShare] = []
    /// Holds and resumes, in order.
    var holds: [HoldChange] = []
    /// Videos asked to be added, in order.
    var addedVideos: [AddedVideo] = []
}

/// One screen the scripted engine was asked to share again: the media session and the selection.
struct ScriptedScreenShare: Sendable, Equatable {
    /// The media session.
    let session: MediaSessionID
    /// The content shared.
    let selection: ScreenShareSelection
}

/// No pictures: the call window shows its controls only.
struct NoCallPictures: CallVideoSurfaces {
    /// None.
    func remoteVideo(for session: MediaSessionID) -> NSView? {
        nil
    }

    /// None.
    func localPreview(for session: MediaSessionID) -> CALayer? {
        nil
    }

    /// Nothing to sample.
    func setQualitySampling(_ visibility: WindowVisibility, for session: MediaSessionID) {}
}

/// Records the pages an operation's browser step opened instead of opening the default browser.
final class RecordedPages: BrowserPageOpener {
    /// The pages opened, oldest first.
    private let pages = Mutex<[URL]>([])

    /// None yet.
    init() {}

    /// The pages opened, oldest first.
    var opened: [URL] {
        pages.withLock { $0 }
    }

    /// Records `url`.
    func open(_ url: URL) async {
        pages.withLock { $0.append(url) }
    }
}

/// Records the System Settings panes the window asked for instead of opening System Settings.
@MainActor
final class RecordedSettingsPanes: SystemSettingsOpening {
    /// The panes asked for, in order.
    private(set) var opened: [SystemSettingsPane] = []

    /// None yet.
    init() {}

    /// Records `pane`.
    func open(_ pane: SystemSettingsPane) {
        opened.append(pane)
    }
}

/// The operating system's events as a test posts them (PN 1.3.6): what the process sees of the network path, so a test
/// takes the Mac offline and back without a real interface changing. A new subscriber first hears the path last
/// posted, as `NWPathMonitor` reports its current status first.
final class ScriptedSystemEvents: SystemEvents {
    /// The subscribers and the path last posted.
    private let state = Mutex(ScriptedSystemEventsState())

    /// A source that has posted nothing.
    init() {}

    /// The events from now on, after the path last posted.
    func events() -> TrackedStream<SystemEvent> {
        let pair = TrackedStream<SystemEvent>.makeStream()
        let continuation = pair.continuation
        state.withLock { state in
            state.subscribers.append(continuation)
            if let path = state.path {
                continuation.yield(.path(path))
            }
        }
        return pair.stream
    }

    /// Delivers `event` to every subscriber.
    func post(_ event: SystemEvent) {
        let subscribers = state.withLock { state -> [TrackedStream<SystemEvent>.Continuation] in
            if case .path(let path) = event {
                state.path = path
            }
            return state.subscribers
        }
        for subscriber in subscribers {
            subscriber.yield(event)
        }
    }

    /// The Mac has no network path.
    func goOffline() {
        post(.path(.unsatisfied))
    }

    /// The Mac has a path again, through Wi-Fi.
    func goOnline() {
        post(.path(.satisfied(PrimaryInterface(name: "en0"))))
    }
}

/// The subscribers of a `ScriptedSystemEvents` and the path it last posted.
private struct ScriptedSystemEventsState: Sendable {
    /// Every stream handed out.
    var subscribers: [TrackedStream<SystemEvent>.Continuation] = []
    /// The path last posted, if any.
    var path: FabricRuntime.PathStatus?
}

/// The Mac's time zone as a test sets it, with a private center a test posts `NSSystemTimeZoneDidChange` to: the
/// composed window's own profile reads the zone and waits on the center, so the follow of a shared `m.tz` runs without
/// the Mac's settings.
final class HandTimeZone: Sendable {
    /// The center the scene's changes are posted to.
    let center = NotificationCenter()
    /// The zone now.
    private let zone: Mutex<TimeZone>

    /// A Mac in `zone`.
    init(_ zone: TimeZone) {
        self.zone = Mutex(zone)
    }

    /// The composition's view of it.
    var parts: SystemTimeZone {
        SystemTimeZone(center: center, current: { [self] in zone.withLock { $0 } })
    }

    /// Moves the Mac to `zone` and posts the change, as macOS does when the user picks another zone.
    func move(to zone: TimeZone) {
        self.zone.withLock { $0 = zone }
        center.post(name: .NSSystemTimeZoneDidChange, object: nil)
    }
}
