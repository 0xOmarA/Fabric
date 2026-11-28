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
import Testing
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

/// The scene's wire with no network (docs/TESTING.md 2, "Servers"; ES 1.13.5): it counts every request the coordinator
/// starts and holds each until the test answers it, as a server that has not answered yet does. A test scripts a
/// homeserver's answers per method and path (`answer(_:_:status:body:)`, `answer(_:pathPrefix:status:body:)`, or
/// `answerOnce` for the next request only), serves the paths under a prefix as account data the server keeps
/// (`keepAccountData(_:pathPrefix:)`: a read answers what the last write to its path stored), loses the answers of the
/// next requests to a path (`loseAnswers`: the request left and its connection dropped), or fails the requests held now
/// as not connected (`failHeld()`). Nothing fails by itself: an offline test scripts its failure.
///
/// A request held waits on FabricNet's exchange wait (`net.exchange`), which the scene counts as rest, so a scene whose
/// requests are all held is at rest and a wait whose condition does not hold fails there. An answer scripted later
/// answers the held requests it applies to, oldest first, as a server answers a request it held. A standing answer is
/// served to every request of its path, as a server that answers at once does (a standing `/sync` answer that names the
/// position the poll came from and carries nothing else is a poll with nothing new, which sync's non-advancing guard
/// spaces on the clock), except a poll from the position a standing answer with data leads to: that answer is the
/// batch the client already has, so the wire holds the poll, as a server holds a long poll with nothing new, until a
/// later script answers it. A standing answer with data is therefore served once per position, never in a loop the
/// client cannot leave (sync applying the same batch again and again, busy without a tracked wait, so the scene never
/// rests and a wait lasts as long as the machine takes to find a gap between two batches).
///
/// An answer is handed to the process on the wire's own serial queue after `start` returns, in the order the wire
/// decided the answers; until then it counts as in flight (`answersInFlight`), and the scene is not at rest. A
/// download's 2xx answer is written to the download's file, as URL loading writes it, so the scripted bytes become the
/// downloaded file.
final class HeldTransport: HTTPTransport {
    /// The requests started, in order.
    private let started = Mutex<[StartedRequest]>([])
    /// Woken by each start and by each answer handed to the process: the scene's wake, so `settle` sees the wire.
    private let arrived: WakeSignal
    /// Answers decided but not yet handed to the process.
    private let pending = Mutex(0)
    /// The scripts (standing, one-time, deferred and prefix answers, losses and the account data kept) and the requests
    /// held, under one lock, so a request is decided and held in one step and a script set meanwhile always sees it.
    private let state = Mutex(WireState())
    /// Where answers are handed over: one serial queue, so they reach the process in the order the wire decided them.
    private let handOver = DispatchQueue(label: "app.fabric.test.heldWire")

    /// How a test's waits for the wire's requests run: the scene's settle, so a wait for a request that never starts
    /// fails at rest.
    private let waiter: SceneWaiter

    /// A wire that has seen nothing, waking `wake` at each start and each answer it hands over, its waits run by
    /// `waiter`.
    init(wake: WakeSignal, waiter: SceneWaiter) {
        arrived = wake
        self.waiter = waiter
    }

    /// Answers every later `method` request to `path`, and the ones held now, with `status` and the JSON text `body`.
    func answer(_ method: HTTPMethod, _ path: String, status: Int, body: String) {
        deliver(state.withLock { $0.script { $0.standing["\(method) \(path)"] = ScriptedAnswer.of(status: status, body: body) } })
    }

    /// Answers every `method` request to `path` with `status` and `body` from the moment the first `trigger` request to
    /// `triggerPath` starts, before that request is answered: the server's state after a write the test waits for (the
    /// read-back and the sync echo of a `PUT`), without a race between the write and the test changing the script.
    func answer(_ method: HTTPMethod, _ path: String, status: Int, body: String, onceStarted trigger: HTTPMethod, _ triggerPath: String) {
        let answer = DeferredAnswer(key: "\(method) \(path)", answer: ScriptedAnswer.of(status: status, body: body))
        state.withLock { $0.scripts.deferred["\(trigger) \(triggerPath)", default: []].append(answer) }
    }

    /// Answers the next `method` request to `path` (the oldest held one, if any) with `status` and the JSON text `body`,
    /// once, before the standing answer: a server whose first answer differs from its later ones (a challenge, then
    /// success). Several calls answer the next requests in the order they were made.
    func answerOnce(_ method: HTTPMethod, _ path: String, status: Int, body: String) {
        deliver(state.withLock { $0.script { $0.queued["\(method) \(path)", default: []].append(ScriptedAnswer.of(status: status, body: body)) } })
    }

    /// Answers every later `method` request whose path starts with `prefix`, and the ones held now, with `status` and the
    /// JSON text `body`.
    func answer(_ method: HTTPMethod, pathPrefix prefix: String, status: Int, body: String) {
        deliver(state.withLock { $0.script { $0.prefixed["\(method) \(prefix)"] = .fixed(ScriptedAnswer.of(status: status, body: body)) } })
    }

    /// Answers every later `method` request whose path starts with `prefix`, and the ones held now, with `status` and the
    /// raw `bytes` (a download's ciphertext).
    func answer(_ method: HTTPMethod, pathPrefix prefix: String, status: Int, bytes: [UInt8]) {
        deliver(state.withLock { $0.script { $0.prefixed["\(method) \(prefix)"] = .fixed(ScriptedAnswer(status: status, body: bytes)) } })
    }

    /// Answers every later `method` request whose path starts with `prefix` and that carries `authorization`, and the
    /// ones held now, with `status` and the JSON text `body`, before any other answer: one account's refusal on a path
    /// several accounts of the same user share (the account's one rollback-marker document).
    func answer(_ method: HTTPMethod, pathPrefix prefix: String, authorization: RequestAuthorization, status: Int, body: String) {
        deliver(
            state.withLock {
                $0.script { $0.credentialed.append(CredentialedAnswer(prefix: "\(method) \(prefix)", authorization: authorization, answer: ScriptedAnswer.of(status: status, body: body))) }
            })
    }

    /// Serves the later `access` requests whose path starts with `prefix`, and the ones held now, as a server keeps
    /// account data: a write (`PUT`) stores its body under its path and is answered `200 {}`; a read (`GET`) is answered
    /// the body the last write to its path stored, `404 M_NOT_FOUND` before any (the spec's answer for account data never
    /// set). What the wire stored stays when a test scripts another answer for a while, as the server's data does, so
    /// a read served again after a refusal answers the last write the wire took. A write whose answer the test loses
    /// (`loseAnswers`) never reaches the data. An exact or a longer prefix answer the test scripts wins, as with any
    /// prefix answer.
    func keepAccountData(_ access: AccountDataAccess, pathPrefix prefix: String) {
        deliver(state.withLock { $0.script { $0.prefixed["\(access.method) \(prefix)"] = .accountData(access) } })
    }

    /// Holds every later `method` request to `path` that no one-time answer answers, over the standing answer of its path
    /// or its prefix: a server that has not answered yet. A later `answerOnce` answers a held one.
    func hold(_ method: HTTPMethod, _ path: String) {
        state.withLock { _ = $0.scripts.holding.insert("\(method) \(path)") }
    }

    /// Holds every later `method` request whose path starts with `prefix` (a send whose transaction the test cannot know
    /// beforehand), as `hold` holds one path.
    func hold(_ method: HTTPMethod, under prefix: String) {
        state.withLock { _ = $0.scripts.holdingPrefixes.insert("\(method) \(prefix)") }
    }

    /// Loses the answers of the next `times` `method` requests to `path`: they leave and their connection drops.
    func loseAnswers(_ method: HTTPMethod, _ path: String, times: Int) {
        state.withLock { $0.scripts.losses["\(method) \(path)"] = times }
    }

    /// The `method` requests whose path starts with `prefix`, by path, in order.
    func paths(_ method: HTTPMethod, prefix: String) -> [String] {
        started.withLock { $0.filter { $0.method == method && $0.path.hasPrefix(prefix) }.map(\.path) }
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

    /// The first request started that is not a `GET` and whose path starts with `prefix`; none yet when no such request
    /// started.
    func writeStarted(under prefix: String) -> StartedWrite? {
        started.withLock { started in
            started.first { $0.method != .get && $0.path.hasPrefix(prefix) }.map { StartedWrite(method: $0.method, path: $0.path, seen: $0.seen) }
        }
    }

    /// The number of requests held now.
    var heldCount: Int {
        state.withLock { $0.held.count }
    }

    /// The methods and paths of the requests held now, oldest first: what a scene that came to rest is waiting for.
    var heldKeys: [String] {
        state.withLock { $0.held.keys }
    }

    /// Counts the request and answers it as scripted, or holds it until a script answers it or the test fails it.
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
        let key = "\(request.method) \(path)"
        started.withLock { $0.append(StartedRequest(method: request.method, url: request.url.absoluteString, path: path, seen: seen)) }
        let waiting = HeldRequest(
            key: key, path: path, since: query.first { $0.name == "since" }?.value, body: body, authorization: request.authorization,
            destination: request.destination, observer: observer)
        let start = state.withLock { $0.start(waiting) }
        arrived.notify()
        deliver(start.deliveries)
        guard let ticket = start.heldTicket else {
            return InertHandle()
        }
        return HeldHandle { [self] in
            guard let request = state.withLock({ $0.held.take(ticket) }) else {
                return
            }
            request.observer.transportFinished(.cancelled(.notStarted))
            arrived.notify()
        }
    }

    /// Nothing is open.
    func flushConnections() async {}

    /// The first request that is not a `GET` and whose path starts with `prefix`, once one started; `nil`, with the
    /// issue recorded, when the scene comes to rest first. A test that expects one write waits for it here and checks
    /// its path and body, so a write to the wrong place fails at rest instead of the test waiting for an echo.
    @MainActor
    func firstWrite(under prefix: String, sourceLocation: SourceLocation = #_sourceLocation) async -> StartedWrite? {
        await waiter.settle(until: { self.writeStarted(under: prefix) != nil }, sourceLocation: sourceLocation)
        return writeStarted(under: prefix)
    }

    /// Settles the scene until at least `requests` `method` requests whose path starts with `prefix` started.
    @MainActor
    func waitForRequests(_ requests: Int, _ method: HTTPMethod, prefix: String, sourceLocation: SourceLocation = #_sourceLocation) async {
        await waiter.settle(until: { self.paths(method, prefix: prefix).count >= requests }, sourceLocation: sourceLocation)
    }

    /// Settles the scene until at least `requests` requests started.
    @MainActor
    func waitForRequests(_ requests: Int, sourceLocation: SourceLocation = #_sourceLocation) async {
        await waiter.settle(until: { self.count >= requests }, sourceLocation: sourceLocation)
    }

    /// Reports `percent` of the body of every `method` request held now whose path starts with `prefix` as sent, oldest
    /// first, before returning (`TransportObserver.transportSent(totalBytes:)`): what URL loading reports while an
    /// upload's body leaves and the server has not answered yet. The totals reported, one per request.
    @discardableResult
    func reportSent(percent: Int, of method: HTTPMethod, pathPrefix prefix: String) -> [Int64] {
        let requests = state.withLock { $0.held.requests(keyPrefix: "\(method) \(prefix)") }
        let totals = requests.map { request -> Int64 in
            let total = Int64(request.body.count) * Int64(percent) / 100
            request.observer.transportSent(totalBytes: total)
            return total
        }
        if !requests.isEmpty {
            arrived.notify()
        }
        return totals
    }

    /// Fails every request held now as not connected, in arrival order, before returning; the number failed. A test
    /// that takes the network away fails what is in flight here.
    @discardableResult
    func failHeld() -> Int {
        let requests = state.withLock { $0.held.takeAll() }
        for request in requests {
            request.observer.transportFinished(.failed(.notConnectedToInternet, .notStarted))
        }
        if !requests.isEmpty {
            arrived.notify()
        }
        return requests.count
    }

    /// The response `answer` makes: a JSON body in memory, except a download's whole 2xx body, which is written to the
    /// download's file as URL loading writes it, its head recorded, and handed over as that file (a download answered
    /// this way completes with the answer's bytes as the file).
    private static func response(to answer: ScriptedAnswer, into destination: BodyDestination) -> TransportResponse {
        let json = ResponseHeaders(fields: [ResponseHeaders.Field(name: "Content-Type", value: "application/json")])
        guard case .file(let plan) = destination, case .wholeBody = plan.start, (200..<300).contains(answer.status) else {
            return TransportResponse(status: answer.status, headers: json, body: .memory(answer.body))
        }
        let headers = ResponseHeaders(fields: [ResponseHeaders.Field(name: "Content-Type", value: "application/octet-stream")])
        plan.head.record(ResponseHead(status: answer.status, headers: headers))
        guard (try? Data(answer.body).write(to: plan.url)) != nil, let file = try? FileByteSource(url: plan.url) else {
            return TransportResponse(status: answer.status, headers: json, body: .memory(answer.body))
        }
        return TransportResponse(status: answer.status, headers: headers, body: .source(file))
    }

    /// Hands each outcome to its observer on another thread, counted in flight until handed over.
    private func deliver(_ deliveries: [Delivery]) {
        guard !deliveries.isEmpty else {
            return
        }
        pending.withLock { $0 += deliveries.count }
        for delivery in deliveries {
            let observer = delivery.observer
            handOver.async { [self] in
                defer {
                    pending.withLock { $0 -= 1 }
                    arrived.notify()
                }
                switch delivery.outcome {
                case .lost:
                    observer.transportFinished(.failed(.networkConnectionLost, .started))
                case .answered(let answer):
                    observer.transportReceivedHead()
                    observer.transportReceived(byteCount: answer.body.count)
                    observer.transportFinished(.response(Self.response(to: answer, into: delivery.destination)))
                }
            }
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

/// A write request the wire saw start (`HeldTransport.firstWrite(under:)`).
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
    /// A response of `status` with the JSON text `body`.
    static func of(status: Int, body: String) -> ScriptedAnswer {
        ScriptedAnswer(status: status, body: Array(body.utf8))
    }

    /// A response of `status` with `body`.
    init(status: Int, body: [UInt8]) {
        self.status = status
        self.body = body
    }

    /// The spec's answer to a read of account data never set: `404 M_NOT_FOUND`.
    static let accountDataNotFound = of(status: 404, body: #"{"errcode":"M_NOT_FOUND","error":"Account data not found"}"#)

    /// Whether this answer repeats, to a poll from `since`, data the client already has: its body's `next_batch` is that
    /// position and it carries more than the position, so it is the batch that led there, which a server never sends
    /// again and would hold the poll instead. A poll without `since` (the first), an answer without `next_batch` (an
    /// error, any other endpoint) and an empty poll's answer (only `next_batch`, which sync's non-advancing guard spaces
    /// on the clock) never repeat.
    func repeatsData(to since: String?) -> Bool {
        guard let since, let value = try? JSONDocument.parse(body).root.value(), case .object(let object) = value else {
            return false
        }
        return object["next_batch"] == .string(since) && object.keys.contains { $0 != "next_batch" }
    }
}

/// Which requests for account data a held wire keeps (`HeldTransport.keepAccountData(_:pathPrefix:)`).
enum AccountDataAccess: Sendable {
    /// Reads (`GET`): answered what the last write to the path stored.
    case read
    /// Writes (`PUT`): stored under their path and taken.
    case write

    /// The method of these requests.
    var method: HTTPMethod {
        switch self {
        case .read: .get
        case .write: .put
        }
    }
}

/// A held wire's standing answer to the requests of a path prefix.
private enum PrefixedAnswer {
    /// The same answer to every request.
    case fixed(ScriptedAnswer)
    /// The account data the wire keeps under the prefix: a write is stored, a read answers what was stored.
    case accountData(AccountDataAccess)
}

/// The scripts of a held wire: what it answers, once or always, and which answers it loses.
private struct WireScripts {
    /// The standing answers, by method and path.
    var standing: [String: ScriptedAnswer] = [:]
    /// Answers that replace standing ones once a request of their trigger starts, by the trigger's method and path.
    var deferred: [String: [DeferredAnswer]] = [:]
    /// The standing answers by method and path prefix, for paths that end in a value the test does not know (the
    /// transaction ID a producer generates, the device an account data type names); an exact answer wins, then the
    /// longest prefix.
    var prefixed: [String: PrefixedAnswer] = [:]
    /// The standing answers for one credential's requests by method and path prefix, which win over every other.
    var credentialed: [CredentialedAnswer] = []
    /// The account data the wire keeps (`HeldTransport.keepAccountData(_:pathPrefix:)`): the body of the last write
    /// taken, by path.
    var accountData: [String: [UInt8]] = [:]
    /// How many more answers to each method and path are lost.
    var losses: [String: Int] = [:]
    /// Answers for the next requests to a method and path, oldest first, each used once before the standing answer.
    var queued: [String: [ScriptedAnswer]] = [:]
    /// The methods and paths whose requests are held unless a one-time answer answers them.
    var holding: Set<String> = []
    /// The methods and path prefixes whose requests are held unless a one-time answer answers them.
    var holdingPrefixes: Set<String> = []

    /// Makes the deferred answers whose trigger is `key` standing; whether there were any.
    mutating func release(after key: String) -> Bool {
        guard let released = deferred.removeValue(forKey: key) else {
            return false
        }
        for item in released {
            standing[item.key] = item.answer
        }
        return true
    }

    /// What the wire does with a request that just started: loses its answer, answers it, or holds it.
    mutating func decide(for request: HeldRequest) -> WireDecision {
        if let left = losses[request.key], left > 0 {
            losses[request.key] = left - 1
            return .lose
        }
        if let answer = answer(for: request) {
            return .answer(answer)
        }
        return .hold
    }

    /// The answer the scripts give `request` now, if any: its next one-time answer, else its standing answer (exact,
    /// then the longest prefix). A write to account data the wire keeps is stored here, as the server takes it.
    mutating func answer(for request: HeldRequest) -> ScriptedAnswer? {
        if var next = queued[request.key], !next.isEmpty {
            let answer = next.removeFirst()
            queued[request.key] = next
            return answer
        }
        if holding.contains(request.key) || holdingPrefixes.contains(where: { request.key.hasPrefix($0) }) {
            return nil
        }
        if let credentialed = credentialed.last(where: { request.key.hasPrefix($0.prefix) && request.authorization == $0.authorization }) {
            return credentialed.answer
        }
        let byPrefix = prefixed.filter { request.key.hasPrefix($0.key) }.max { $0.key.count < $1.key.count }?.value
        switch standing[request.key].map(PrefixedAnswer.fixed) ?? byPrefix {
        case .none:
            return nil
        case .fixed(let standing):
            return standing.repeatsData(to: request.since) ? nil : standing
        case .accountData(.write):
            accountData[request.path] = request.body
            return ScriptedAnswer.of(status: 200, body: "{}")
        case .accountData(.read):
            return accountData[request.path].map { ScriptedAnswer(status: 200, body: $0) } ?? ScriptedAnswer.accountDataNotFound
        }
    }
}

/// A held wire's scripts and held requests, changed together.
private struct WireState {
    /// The scripts.
    var scripts = WireScripts()
    /// The requests held.
    var held = HeldRequests()

    /// Changes the scripts with `change` and takes the held requests they now answer, oldest first.
    mutating func script(_ change: (inout WireScripts) -> Void) -> [Delivery] {
        change(&scripts)
        return answerHeld()
    }

    /// Decides `request`, which just started: the deferred answers it releases become standing, it is lost, answered or
    /// held, and the held requests the released answers now answer are taken.
    mutating func start(_ request: HeldRequest) -> WireStart {
        let released = scripts.release(after: request.key)
        var deliveries: [Delivery] = []
        var ticket: Int?
        switch scripts.decide(for: request) {
        case .lose: deliveries.append(Delivery(observer: request.observer, destination: request.destination, outcome: .lost))
        case .answer(let answer): deliveries.append(Delivery(observer: request.observer, destination: request.destination, outcome: .answered(answer)))
        case .hold: ticket = held.hold(request)
        }
        if released {
            deliveries += answerHeld()
        }
        return WireStart(deliveries: deliveries, heldTicket: ticket)
    }

    /// Takes the held requests the scripts answer now, oldest first.
    private mutating func answerHeld() -> [Delivery] {
        var scripts = scripts
        defer { self.scripts = scripts }
        return held.takeAnswered { scripts.answer(for: $0) }
    }
}

/// What starting one request on a held wire decided.
private struct WireStart {
    /// The outcomes to hand over: the request's own unless it is held, and those of held requests a released answer
    /// answers.
    let deliveries: [Delivery]
    /// The request's ticket when it is held.
    let heldTicket: Int?
}

/// What a held wire does with a request that just started.
private enum WireDecision {
    /// Its answer is lost: it left and its connection dropped.
    case lose
    /// It is answered.
    case answer(ScriptedAnswer)
    /// It is held until a script answers it or the test fails it.
    case hold
}

/// How one exchange of a held wire ends.
private enum WireOutcome {
    /// Its answer was lost.
    case lost
    /// It was answered.
    case answered(ScriptedAnswer)
}

/// One outcome on its way to the exchange's observer.
private struct Delivery {
    /// The exchange's observer.
    let observer: any TransportObserver
    /// Where the exchange's body goes.
    let destination: BodyDestination
    /// How the exchange ends.
    let outcome: WireOutcome
}

/// A request a held wire holds.
private struct HeldRequest {
    /// Its method and path.
    let key: String
    /// Its URL path, without the query: where account data the wire keeps is stored.
    let path: String
    /// Its `since` query item: the stream position a `/sync` poll came from; none for any other request.
    let since: String?
    /// Its body bytes: what a write to account data the wire keeps stores.
    let body: [UInt8]
    /// Its credential.
    let authorization: RequestAuthorization
    /// Where its response body goes.
    let destination: BodyDestination
    /// Its exchange's observer.
    let observer: any TransportObserver
}

/// A standing answer for the requests of one credential whose method and path start with `prefix`.
private struct CredentialedAnswer {
    /// The method and path prefix.
    let prefix: String
    /// The credential.
    let authorization: RequestAuthorization
    /// The answer.
    let answer: ScriptedAnswer
}

/// The requests a held wire holds, by ticket.
private struct HeldRequests {
    /// The requests by ticket.
    private var requests: [Int: HeldRequest] = [:]
    /// The tickets in arrival order.
    private var order: [Int] = []
    /// The last ticket issued.
    private var lastTicket = 0

    /// How many are held.
    var count: Int {
        requests.count
    }

    /// Holds `request`; its ticket.
    mutating func hold(_ request: HeldRequest) -> Int {
        lastTicket += 1
        requests[lastTicket] = request
        order.append(lastTicket)
        return lastTicket
    }

    /// The methods and paths of the requests held, oldest first.
    var keys: [String] {
        order.compactMap { requests[$0]?.key }
    }

    /// The requests held whose method and path start with `prefix`, oldest first, left held.
    func requests(keyPrefix prefix: String) -> [HeldRequest] {
        order.compactMap { requests[$0] }.filter { $0.key.hasPrefix(prefix) }
    }

    /// Removes and returns the request of `ticket`, if it is still held.
    mutating func take(_ ticket: Int) -> HeldRequest? {
        order.removeAll { $0 == ticket }
        return requests.removeValue(forKey: ticket)
    }

    /// Removes and returns every held request, in arrival order.
    mutating func takeAll() -> [HeldRequest] {
        let taken = order.compactMap { requests[$0] }
        requests = [:]
        order = []
        return taken
    }

    /// Removes the requests `answer` answers, oldest first, and returns them with their answers.
    mutating func takeAnswered(by answer: (HeldRequest) -> ScriptedAnswer?) -> [Delivery] {
        var answered: [Delivery] = []
        for ticket in order {
            guard let request = requests[ticket], let reply = answer(request) else {
                continue
            }
            requests[ticket] = nil
            answered.append(Delivery(observer: request.observer, destination: request.destination, outcome: .answered(reply)))
        }
        order.removeAll { requests[$0] == nil }
        return answered
    }
}

/// The handle of a request that was answered or lost.
private struct InertHandle: TransportHandle {
    /// Nothing to cancel.
    func cancel() {}
}

/// The handle of a held request: cancelling ends it cancelled unless it was answered or failed already.
private struct HeldHandle: TransportHandle {
    /// Ends the held request.
    let end: @Sendable () -> Void

    /// Ends the held request cancelled.
    func cancel() {
        end()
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
    /// The scene that runs `waitFor(_:)`, when the milestones are a scene's.
    private let waiter: SceneWaiter?

    /// Nothing recorded, waking `wake` at each milestone; `waiter` runs the waits for milestones when they are a
    /// scene's.
    init(wake: WakeSignal = WakeSignal(), waiter: SceneWaiter? = nil) {
        added = wake
        self.waiter = waiter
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

    /// Returns once a milestone of `kind` was recorded: a scene's milestones settle the scene, which fails the wait at
    /// rest; others wait for the next milestone until the calling task is cancelled.
    @MainActor
    func waitFor(_ kind: String, sourceLocation: SourceLocation = #_sourceLocation) async {
        if let waiter {
            await waiter.settle(until: { self.index(of: kind) != nil }, sourceLocation: sourceLocation)
            return
        }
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
    /// The number of requests to quit.
    private(set) var quitRequests = 0

    /// None yet.
    init() {}

    /// Counts the request.
    func activateForDestination() {
        count += 1
    }

    /// Counts the request to quit.
    func requestQuit() {
        quitRequests += 1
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

    /// The file, at once.
    func chooseExportDestination(suggestedName: String, on window: NSWindow?, chosen: @escaping @MainActor (URL?) -> Void) {
        chosen(url)
    }

    /// Nothing to import.
    func chooseImportSource(on window: NSWindow?, chosen: @escaping @MainActor (URL?) -> Void) {
        chosen(nil)
    }

    /// No picture.
    func choosePicture(on window: NSWindow?, chosen: @escaping @MainActor (URL?) -> Void) {
        chosen(nil)
    }
}

/// Frame sources the test drives by hand, one per window, standing in for the display link.
@MainActor
final class HandFrames: FrameSourceMaking {
    /// The sources made, in order.
    private(set) var sources: [HandFrameSource] = []
    /// Woken whenever a source is asked for refreshes: the scene's wake.
    private let wake: WakeSignal
    /// Whether no display shows the windows (hidden, minimized, covered, on another Space): their sources then deliver no
    /// refresh, as a display link does, whatever the scheduler asks for.
    var covered = false {
        didSet {
            for source in sources {
                source.covered = covered
            }
        }
    }

    /// None yet; a source asked for refreshes wakes `wake`.
    init(wake: WakeSignal = WakeSignal()) {
        self.wake = wake
    }

    /// A hand-driven source for `window`.
    func makeSource(for window: NSWindow) -> any FrameSource {
        let source = HandFrameSource(wake: wake)
        source.covered = covered
        sources.append(source)
        return source
    }
}

/// A frame source the test drives by hand: the scheduler resumes it when a client asks for a frame and pauses it when
/// none waits, and the test runs one refresh at a time, so frames are counted rather than timed.
@MainActor
final class HandFrameSource: FrameSource {
    /// The scheduler's refresh handler.
    private var handler: (@MainActor () -> Void)?
    /// Whether the scheduler asked for refreshes and has not paused since.
    private var wanted = false
    /// Whether no display shows the window: a covered source delivers no refresh. Uncovering one the scheduler still
    /// waits on wakes the scene.
    var covered = false {
        didSet {
            if running {
                wake.notify()
            }
        }
    }
    /// Whether a refresh is due: the scheduler wants one and a display shows the window.
    var running: Bool {
        wanted && !covered
    }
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

    /// The scheduler wants refreshes: wakes the scene's waits, unless no display shows the window.
    func resume() {
        wanted = true
        if running {
            wake.notify()
        }
    }

    /// The scheduler wants no refresh.
    func pause() {
        wanted = false
    }

    /// One refresh.
    func refresh() {
        refreshes += 1
        handler?()
    }
}

/// The system browser sheet as a test scripts it: each session the sign-in opens is recorded and ends with the
/// callback URL the test hands it, or never, so OAuth and single sign-on run without a browser.
final class ScriptedBrowser: WebAuthSessionStarting {
    /// The sessions started, in order.
    private(set) var requests: [WebAuthRequest] = []
    /// The end handler of the session started last, until it ends.
    private var ending: (@MainActor (WebAuthSessionEnd) -> Void)?
    /// How often the app closed the sheet itself.
    private(set) var cancellations = 0

    /// A browser with no session.
    init() {}

    /// Records the session; it ends when the test calls `end(_:)`.
    func start(_ request: WebAuthRequest, ended: @escaping @MainActor (WebAuthSessionEnd) -> Void) -> Bool {
        requests.append(request)
        ending = ended
        return true
    }

    /// Forgets the session without ending it, as the app's close of the sheet does.
    func cancel() {
        cancellations += 1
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
/// question asked is recorded, so a command's effect is checked without a sheet. With `holds`, each question and
/// message stays open as a sheet would, until the test answers it or the window dismisses it (an account leaving).
final class ScriptedPrompts: WindowPrompting {
    /// The answer to confirmations.
    var confirmation = PromptAnswer.confirmed
    /// The window each question, choice, text question and message was asked on, in order.
    private(set) var askedOn: [NSWindow?] = []
    /// Answers to particular questions, by their message, which take the place of `confirmation` for them.
    var answers: [String: PromptAnswer] = [:]
    /// The answer to the reaction choice.
    var reaction = ReactionChoice.cancelled
    /// Whether questions and messages stay open until answered or dismissed, instead of being answered at once.
    var holds = false
    /// Where a held question or message begins its stand-in alert sheet on the window it was asked on, as `SheetPrompts`
    /// begins its alert; nil holds it without a sheet.
    var sheets: (any WindowSheets)?
    /// The confirmations asked, in order.
    private(set) var confirmations: [FabricAppRole.Confirmation] = []
    /// The reaction lists offered, in order.
    private(set) var reactionChoices: [[String]] = []
    /// The messages the window told the user, in order.
    private(set) var informations: [String] = []
    /// The titled messages (`inform(_:detail:on:)`), each its title and the detail under it.
    private(set) var titledInformations: [[String]] = []
    /// Who waits for the window to tell something (`informations(atLeast:)`).
    private var informationWaiters: [CheckedContinuation<Void, Never>] = []
    /// Returns once the window has told at least `count` messages: a test that awaits what the window says waits for it
    /// here, not for a scene at rest, which can come before an answer the scene does not count is said (UNSTABLE-1 and
    /// UNSTABLE-2, 2026-11-28). The runner's watchdog ends a wait for a message that never comes.
    func informations(atLeast count: Int) async {
        while informations.count < count {
            await withCheckedContinuation { informationWaiters.append($0) }
        }
    }
    /// The window each of `informations` was told on, in the same order (nil without one).
    private(set) var informedWindows: [ObjectIdentifier?] = []
    /// The restriction alerts the window showed, in order.
    private(set) var alerts: [RestrictionAlert] = []
    /// The button the restriction alert is answered with.
    var alertAnswer = RestrictionAlertButton.ok
    /// The questions and messages that stayed open (`holds`), in the order they were shown.
    private(set) var held: [HeldPrompt] = []
    /// What Open Link…'s sheet answers.
    var linkToOpen = OpenLinkAnswer.cancelled
    /// How often Open Link…'s sheet was asked for.
    private(set) var linkSheets = 0

    /// What Custom Range…'s sheet answers.
    var dateRange = DateRangeAnswer.cancelled
    /// The days each Custom Range… sheet started on, in order.
    private(set) var dateRangeStarts: [ClosedRange<Date>] = []

    /// Records the days Custom Range…'s sheet starts on and answers `dateRange`.
    func chooseDateRange(
        initial: ClosedRange<Date>, latest: Date, calendar: Calendar, on window: NSWindow?, answer: @escaping @MainActor (DateRangeAnswer) -> Void
    ) -> ShownPrompt {
        dateRangeStarts.append(initial)
        answer(dateRange)
        return .gone
    }

    /// Answers Open Link…'s sheet with `linkToOpen`.
    func askForLinkToOpen(on window: NSWindow?, answer: @escaping @MainActor (OpenLinkAnswer) -> Void) -> ShownPrompt {
        linkSheets += 1
        answer(linkToOpen)
        return .gone
    }

    /// Prompts answering cancel to everything until told otherwise.
    init() {}

    /// Records the question and answers it, or holds it open.
    func confirm(_ question: FabricAppRole.Confirmation, on window: NSWindow?, answer: @escaping @MainActor (PromptAnswer) -> Void) -> ShownPrompt {
        askedOn.append(window)
        confirmations.append(question)
        guard holds else {
            answer(answers[question.message] ?? confirmation)
            return .gone
        }
        return hold(question.message, on: window) { answer($0) }
    }

    /// The answer to a question's checkbox; nil answers its default.
    var optionAnswer: Bool?
    /// The checkboxes offered with questions, in order.
    private(set) var options: [ConfirmationOption] = []

    /// Records the question and its checkbox and answers both, or holds it open.
    func confirm(
        _ question: FabricAppRole.Confirmation, option: ConfirmationOption, on window: NSWindow?, answer: @escaping @MainActor (PromptAnswer, Bool) -> Void
    ) -> ShownPrompt {
        askedOn.append(window)
        confirmations.append(question)
        options.append(option)
        let checked = optionAnswer ?? option.isOn
        guard holds else {
            answer(confirmation, checked)
            return .gone
        }
        return hold(question.message, on: window) { answer($0, checked) }
    }

    /// The option a question with a menu of options is answered with, by its title; nil cancels it.
    var optionChoice: String?
    /// The questions asked with a menu of options, each with its options, in order.
    private(set) var optionQuestions: [(question: FabricAppRole.Confirmation, options: [String])] = []
    /// The text a question with a text field is answered with; nil cancels it.
    var textAnswer: String?
    /// The questions asked with a text field, in order.
    private(set) var textQuestions: [FabricAppRole.Confirmation] = []

    /// Records the question and its options and answers with `optionChoice`.
    func chooseOption(
        _ question: FabricAppRole.Confirmation, options: [String], selected: Int?, on window: NSWindow?, answer: @escaping @MainActor (OptionAnswer) -> Void
    ) -> ShownPrompt {
        askedOn.append(window)
        optionQuestions.append((question, options))
        answer(optionChoice.flatMap { options.firstIndex(of: $0) }.map(OptionAnswer.chosen) ?? .cancelled)
        return .gone
    }

    /// Records the question and answers with `textAnswer`.
    func askForText(
        _ question: FabricAppRole.Confirmation, placeholder: String, initial: String, on window: NSWindow?,
        answer: @escaping @MainActor (ReasonAnswer) -> Void
    ) -> ShownPrompt {
        askedOn.append(window)
        textQuestions.append(question)
        answer(textAnswer.map { .confirmed(reason: $0) } ?? .cancelled)
        return .gone
    }

    /// Records the room's new role member picker on its parent.
    func chooseRoleMember(
        _ question: FabricAppRole.Confirmation, picker: RoomRoleMemberPicker, on window: NSWindow?,
        answer: @escaping @MainActor (PersonSuggestion?) -> Void
    ) -> ShownPrompt {
        askedOn.append(window)
        answer(nil)
        return .gone
    }

    /// Records the offer and answers it, or holds it open.
    func chooseReaction(from choices: [String], on window: NSWindow?, answer: @escaping @MainActor (ReactionChoice) -> Void) -> ShownPrompt {
        reactionChoices.append(choices)
        guard holds else {
            answer(reaction)
            return .gone
        }
        let reaction = reaction
        return hold(choices.joined(separator: " "), on: window) { _ in answer(reaction) }
    }

    /// The Location sheets shown, in order.
    private(set) var locationPreviews: [LocationPreview] = []

    /// Records the Location sheet and cancels it, or, with `holds`, holds it open: answering it `.confirmed` is Send
    /// Location with no description.
    func confirmLocation(_ position: LocationPreview, on window: NSWindow?, answer: @escaping @MainActor (LocationAnswer) -> Void) -> ShownPrompt {
        locationPreviews.append(position)
        guard holds else {
            answer(.cancelled)
            return .gone
        }
        return hold(position.coordinates, on: window) { answer($0 == .confirmed ? .send(description: "") : .cancelled) }
    }

    /// Cancels the composer's Add Link and counts it.
    func askForLink(text: String, on window: NSWindow?, answer: @escaping @MainActor (LinkAnswer) -> Void) -> ShownPrompt {
        linkPrompts += 1
        answer(.cancelled)
        return .gone
    }

    /// Times the composer's Add Link was asked.
    private(set) var linkPrompts = 0

    /// The conversation Forward…'s chooser picks; nil cancels it.
    var conversation: RoomId?
    /// The conversations Forward…'s chooser offered, in order.
    private(set) var conversationChoices: [[ConversationChoice]] = []
    /// The message each chooser was about, in order.
    private(set) var forwardedMessages: [FabricUI.MessagePreview?] = []
    /// Lets a fixture change the source card before the chooser confirms the destination.
    var beforeConversationAnswer: () -> Void = {}

    /// Records the offer and answers with `conversation`.
    func chooseConversation(
        from choices: [ConversationChoice], about message: ForwardSubject?, on window: NSWindow?, answer: @escaping @MainActor (ConversationAnswer) -> Void
    ) -> ShownPrompt {
        conversationChoices.append(choices)
        forwardedMessages.append(message?.preview)
        beforeConversationAnswer()
        answer(conversation.map(ConversationAnswer.chosen) ?? .cancelled)
        return .gone
    }

    /// Records the restriction alert and answers it with `alertAnswer`.
    func alert(_ alert: RestrictionAlert, on window: NSWindow?, answer: @escaping @MainActor (RestrictionAlertButton) -> Void) -> ShownPrompt {
        alerts.append(alert)
        answer(alertAnswer)
        return .gone
    }

    /// Records the title and its detail, and the two as one message as `inform` records it.
    func inform(_ title: String, detail: String, on window: NSWindow?) -> ShownPrompt {
        titledInformations.append([title, detail])
        return inform(title + " " + detail, on: window)
    }

    /// Records the message, held open while `holds`.
    func inform(_ message: String, on window: NSWindow?) -> ShownPrompt {
        askedOn.append(window)
        informations.append(message)
        informedWindows.append(window.map(ObjectIdentifier.init))
        let waiting = informationWaiters
        informationWaiters = []
        waiting.forEach { $0.resume() }
        guard holds else {
            return .gone
        }
        return hold(message, on: window) { _ in }
    }

    /// The answer to failures said with Try Again: Cancel unless a test says otherwise, so a failure that repeats never
    /// asks again by itself.
    var retryAnswer = RetryAnswer.cancelled
    /// The failures said with Try Again, in order.
    private(set) var retryOffers: [String] = []

    /// Records the failure and answers `retryAnswer`, or holds it open.
    func informRetrying(_ message: String, on window: NSWindow?, answer: @escaping @MainActor (RetryAnswer) -> Void) -> ShownPrompt {
        retryOffers.append(message)
        guard holds else {
            answer(retryAnswer)
            return .gone
        }
        return hold(message, on: window) { response in answer(response == .confirmed ? .tryAgain : .cancelled) }
    }

    /// The open prompts naming `message`.
    func open(_ message: String) -> [HeldPrompt] {
        held.filter { $0.message == message && $0.isOpen }
    }

    /// Holds a prompt showing `message` open on `window`, as a sheet on it when `sheets` is set; `reply` hears the
    /// test's answer, and the sheet ends once the prompt is answered or dismissed.
    private func hold(_ message: String, on window: NSWindow?, reply: @escaping @MainActor (PromptAnswer) -> Void) -> ShownPrompt {
        var sheet: (window: NSWindow, holder: any SheetHolding)?
        if let sheets, let window {
            let alert = SheetWindow(contentRect: NSRect(x: 0, y: 0, width: 260, height: 120), styleMask: [.titled], backing: .buffered, defer: true)
            alert.isReleasedWhenClosed = false
            sheets.begin(alert, on: window)
            sheet = (alert, sheets.holder(of: window))
        }
        let end = { sheet.map { $0.holder.endSheet($0.window, returnCode: .cancel) } }
        let prompt = HeldPrompt(message: message) { answer in
            end()
            reply(answer)
        }
        held.append(prompt)
        let shown = ShownPrompt { [weak prompt] in
            prompt?.dismissed = true
            end()
        }
        prompt.shown = shown
        return shown
    }
}

/// A question or message `ScriptedPrompts` held open: the test answers it, or the window dismisses it.
@MainActor
final class HeldPrompt {
    /// What it says.
    let message: String
    /// Whether the window dismissed it.
    fileprivate(set) var dismissed = false
    /// Whether the test answered it.
    private(set) var answered = false
    /// Hears the answer.
    private let reply: @MainActor (PromptAnswer) -> Void
    /// The prompt as the window holds it.
    fileprivate weak var shown: ShownPrompt?

    /// A prompt saying `message`, answered through `reply`.
    fileprivate init(message: String, reply: @escaping @MainActor (PromptAnswer) -> Void) {
        self.message = message
        self.reply = reply
    }

    /// Whether it still shows.
    var isOpen: Bool {
        !dismissed && !answered
    }

    /// Answers it as the user's click would.
    func answer(_ answer: PromptAnswer) {
        guard isOpen else {
            return
        }
        answered = true
        shown?.answered()
        reply(answer)
    }
}

/// The call media of the scene: an engine that answers at once and records the media sessions it prepared, and no
/// pictures, so calls run through the production registry, signalling and surfaces without WebRTC or a device.
final class ScriptedCallMedia: CallMediaMaking {
    /// The engine.
    let engine = ScriptedCallEngine()
    /// The screens and windows picked, the same for every account's calls as the engine's picked content is.
    let screens = PickedScreens()
    /// The screen picker the call window's Share My Screen opens.
    let picker: ScriptedScreenPicker

    /// Media with no session yet.
    init() {
        picker = ScriptedScreenPicker(screens: screens)
    }

    /// The engine, no pictures, the screens a test picked and the scripted picker.
    func media() -> CallMediaParts {
        CallMediaParts(engine: engine, surfaces: NoCallPictures(), screens: screens, picker: picker)
    }
}

/// The system's screen picker in a test: never shown; each pick is counted and answered with the test's choice, a
/// screen registered with the scene's picked screens unless the test cancels.
final class ScriptedScreenPicker: ScreenSharePicking {
    /// The picked screens a choice is registered with.
    private let screens: PickedScreens
    /// What the next pick answers: a choice registered under this ID, or nil for the user closing the picker.
    var choice: String? = "window-1"
    /// Whether the picker cannot be shown (`ScreenPick.unavailable`), whatever `choice` says.
    var unavailable = false
    /// Holds each pick until the test releases it, as a picker the user takes their time over; nil answers at once.
    var gate: HeldGate?
    /// How many times the picker was shown.
    private(set) var shown = 0
    /// The selections the picker returned, in order.
    private(set) var picked: [ScreenShareSelection] = []

    /// A picker registering its choices with `screens`.
    init(screens: PickedScreens) {
        self.screens = screens
    }

    /// Counts the showing and answers with the test's choice.
    func pick() async -> ScreenPick {
        shown += 1
        if let gate {
            await gate.pass()
        }
        if unavailable {
            return .unavailable
        }
        guard let choice else {
            return .cancelled
        }
        let selection = ScreenShareSelection(contentID: choice)
        screens.pick(selection)
        picked.append(selection)
        return .picked(selection)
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

    /// How the next sessions' capture is refused, none by default: the privacy setting's `permissionDenied(.screen)`
    /// for a call placed by sharing, for one.
    var prepareRefusal: CallMediaFailure? {
        get { state.withLock { $0.prepareRefusal } }
        set { state.withLock { $0.prepareRefusal = newValue } }
    }

    /// Creates a session, or refuses its capture as `prepareRefusal` says.
    func prepare(_ request: MediaSessionRequest) async throws(CallMediaFailure) -> MediaSessionID {
        if let refusal = state.withLock({ $0.prepareRefusal }) {
            throw refusal
        }
        return state.withLock { state in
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

    /// How a screen added during a call is refused: `noDevice(.screen)` unless a test sets another failure, such as the
    /// privacy setting's `permissionDenied(.screen)`.
    var screenRefusal: CallMediaFailure {
        get { state.withLock { $0.screenRefusal } }
        set { state.withLock { $0.screenRefusal = newValue } }
    }

    /// Records the video asked for. A camera is added at once; a screen is refused as `screenRefusal`, by default
    /// `noDevice(.screen)`, since this engine holds no picked content, as the real engine refuses a selection it holds
    /// none for.
    func addVideo(_ session: MediaSessionID, _ video: AddedVideo) async throws(CallMediaFailure) {
        let refusal = state.withLock { state in
            state.addedVideos.append(video)
            return state.screenRefusal
        }
        if case .screen = video.source {
            throw refusal
        }
    }

    /// Removes nothing.
    func removeVideo(_ session: MediaSessionID, _ stream: MediaStreamID) async {}

    /// Rolls nothing back.
    func rollback(_ session: MediaSessionID) async {}

    /// Ignores mute changes.
    func setMute(_ session: MediaSessionID, _ track: LocalTrackKind, _ state: MuteState) async {}
    /// Sends no tone.
    func sendTone(_ session: MediaSessionID, _ tone: DialTone) async {}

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
    /// How a screen added during a call is refused.
    var screenRefusal = CallMediaFailure.noDevice(.screen)
    /// How a new session's capture is refused, if at all.
    var prepareRefusal: CallMediaFailure?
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

/// Records what the window would have handed VoiceOver instead of posting it: the announcements a screen reader would
/// speak, in order, and the number of notifications (ES 1.8.9; DESIGN.md 3.20.7's accessibility recorder).
@MainActor
final class RecordedAnnouncements: AccessibilityPosting {
    /// The texts announced, in order.
    private(set) var spoken: [String] = []
    /// The priority of each text announced, in order.
    private(set) var priorities: [VoiceOverPriority] = []
    /// Every announcement with its priority and the instant of the scene's clock it was asked for, in order.
    private(set) var requests: [RecordedAnnouncement] = []
    /// The notifications posted.
    private(set) var notifications = 0
    /// The scene's clock, which dates each announcement.
    var clock: (any InstantClock)?

    /// Nothing recorded yet.
    init() {}

    /// Counts the notification.
    func post(_ notification: NSAccessibility.Notification, for element: any NSAccessibilityElementProtocol) {
        notifications += 1
    }

    /// Records `text` with `priority` and the instant of the scene's clock.
    func announce(_ text: String, priority: VoiceOverPriority, from element: any NSAccessibilityElementProtocol) {
        spoken.append(text)
        priorities.append(priority)
        requests.append(RecordedAnnouncement(text: text, priority: priority, at: clock?.now()))
    }
}

/// One announcement the window asked VoiceOver to speak.
struct RecordedAnnouncement: Equatable {
    /// The words.
    let text: String
    /// How urgently.
    let priority: VoiceOverPriority
    /// When, on the scene's clock.
    let at: ContinuousClock.Instant?
}

/// VoiceOver as the window's announcements see it (DESIGN.md 3.32.6: they go out only while it runs): running unless a
/// test turns it off.
@MainActor
final class SceneScreenReader: ScreenReaderStatus {
    /// Whether VoiceOver runs now.
    var state = ScreenReaderState.running

    /// VoiceOver running.
    init() {}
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

/// The held wire under the name the window suites' scripting helpers still use; it holds every request as
/// `HeldTransport` does (U-APP-WINDOW renames those helpers when it ports the window suites).
typealias CountingTransport = HeldTransport

/// Fabric as the active application, as the user sees it while looking at the window: the ring mirror shows for every
/// ring (DESIGN.md 3.25.3), whatever the test process's own activation is, until a test makes another application active.
final class ActiveApplication: AppActivitySource {
    /// Whether Fabric is active now.
    private(set) var current = AppActivity.active
    /// The observers, in the order they asked.
    private var observers: [@MainActor (AppActivity) -> Void] = []

    /// Active.
    init() {}

    /// Remembers the observer.
    func observe(_ onChange: @escaping @MainActor (AppActivity) -> Void) -> ActivityObservation {
        observers.append(onChange)
        return ActivityObservation()
    }

    /// Fabric becomes active or stops being active, as an activation change of the system would tell it.
    @MainActor
    func set(_ activity: AppActivity) {
        current = activity
        observers.forEach { $0(activity) }
    }
}

/// The Mac a scene's window reads its capture devices from (ES 1.6.6, E5): two cameras, the camera allowed and the
/// microphone not yet asked, and a verification camera the test drives. Nothing reads the Mac the test runs on, and
/// nothing opens a camera or asks for a permission.
@MainActor
final class SceneCapture {
    /// The cameras the scene's Mac lists, in its order.
    nonisolated static let cameras = [
        CameraDescription(uniqueID: "CAM-STUDIO", name: "Studio Display Camera"), CameraDescription(uniqueID: "CAM-BUILTIN", name: "FaceTime HD Camera"),
    ]
    /// The capture permissions, and the prompts asked for, none of them shown.
    let access = SceneCaptureAccess(camera: .authorized, microphone: .notDetermined)
    /// The verification sheet's camera.
    let qrCameras = ScriptedQRCodeCameras()

    /// The parts a composition reads.
    var parts: CaptureParts {
        CaptureParts(cameras: ListedCameras(Self.cameras), access: access, qrCameras: qrCameras)
    }
}

/// A fixed list of cameras.
struct ListedCameras: CameraListing {
    /// The cameras.
    let listed: [CameraDescription]

    /// A listing of `listed`.
    init(_ listed: [CameraDescription]) {
        self.listed = listed
    }

    /// The cameras.
    func cameras() -> [CameraDescription] {
        listed
    }
}

/// Capture permissions fixed by the test, which records each status read and each prompt asked for and answers every
/// prompt `denied` without showing anything.
final class SceneCaptureAccess: CaptureAccessProvider, Sendable {
    /// The camera's status.
    let camera: CaptureAuthorization
    /// The microphone's status.
    let microphone: CaptureAuthorization
    /// The statuses read and the prompts asked for, in order.
    private let log = Mutex<[String]>([])

    /// Permissions with these statuses.
    init(camera: CaptureAuthorization, microphone: CaptureAuthorization) {
        self.camera = camera
        self.microphone = microphone
    }

    /// What was read and asked, in order: `read camera`, `asked microphone`.
    var asked: [String] {
        log.withLock { $0 }
    }

    /// Both devices are present.
    func presence(of device: CaptureDevice) -> DevicePresence {
        .present
    }

    /// The fixed status.
    func authorization(for device: CaptureDevice) -> CaptureAuthorization {
        log.withLock { $0.append("read \(device)") }
        return device == .camera ? camera : microphone
    }

    /// Records the prompt and answers `denied`.
    func requestAccess(for device: CaptureDevice) async -> AccessAnswer {
        log.withLock { $0.append("asked \(device)") }
        return .denied
    }
}

/// A verification camera the test drives: each scan is recorded with its handlers, and the test hands a scan a code or
/// a failure. Nothing opens a camera.
@MainActor
final class ScriptedQRCodeCameras: QRCodeCameras {
    /// The scans started, in order.
    private(set) var scans: [ScriptedQRCodeScan] = []

    /// Records a scan.
    func scan(
        in view: NSView, found: @escaping @MainActor ([UInt8]) -> Void, failed: @escaping @MainActor (CameraScanFailure) -> Void
    ) -> any QRCodeScan {
        let scan = ScriptedQRCodeScan(view: view, found: found, failed: failed)
        scans.append(scan)
        return scan
    }
}

/// One scan of `ScriptedQRCodeCameras`.
@MainActor
final class ScriptedQRCodeScan: QRCodeScan {
    /// The view the scan shows its preview in.
    let view: NSView
    /// Receives a code.
    let found: @MainActor ([UInt8]) -> Void
    /// Receives a failure.
    let failed: @MainActor (CameraScanFailure) -> Void
    /// Whether the scan was stopped.
    private(set) var stopped = false

    /// A scan in `view` reporting to these handlers.
    init(view: NSView, found: @escaping @MainActor ([UInt8]) -> Void, failed: @escaping @MainActor (CameraScanFailure) -> Void) {
        self.view = view
        self.found = found
        self.failed = failed
    }

    /// Records the stop.
    func stop() {
        stopped = true
    }
}
