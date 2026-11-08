import FabricAPI
import FabricCore
import FabricJSON
import FabricProtocol
import FabricStore
import FabricSync
import FabricTestTime
import Foundation
import Synchronization

/// A homeserver of one scripted room for unit tests of pagination, fetch by ID and repair: it answers
/// `/messages`, `/context`, `/event` and `/state` from a `ServerRoom` exactly as a spec-following server does
/// (tokens `t<i>` name the position before event `i`), with full event JSON, so every response goes through
/// the endpoints' real decoders.
///
/// Tests can make the next requests of one endpoint fail with a status, answer with a scripted body, or wait
/// until released; every request is logged. A held request waits at a tracked wait, so a manual clock's `settle()`
/// counts it as idle, and `awaitHeld(_:count:)` returns once that many requests of an endpoint have been held, so a
/// test acts on a held request with no polling. The weaker oracle of a scripted server is labelled by the tests
/// that use it; the integration suite checks the same behaviour against tuwunel.
actor ScriptedHomeserver: RequestSender {
    /// The room's history.
    private(set) var server: ServerRoom
    /// The state `/state` returns.
    private var state: [JSONValue] = []
    /// Scripted answers per endpoint, oldest first.
    private var scripts: [ScriptedEndpoint: [HomeserverAnswer]] = [:]
    /// Requests held until released, per endpoint.
    private var held: [ScriptedEndpoint: [TrackedResumer<Void, Never>]] = [:]
    /// The requests held so far, per endpoint, released or not.
    private let heldCounts = Mutex<[ScriptedEndpoint: CountWaiters]>([:])
    /// How many coming requests of an endpoint to hold.
    private var holds: [ScriptedEndpoint: Int] = [:]
    /// Every request, in arrival order.
    private(set) var log: [ScriptedRequest] = []
    /// The clocks of the fixture that drives the server: an answer is received at their continuous reading, so arrival
    /// instants move only when the test moves them.
    private let time: TimeSource

    /// A server holding `server`'s room, stamping its answers with `time`'s continuous clock.
    init(_ server: ServerRoom, time: TimeSource) {
        self.server = server
        self.time = time
    }

    /// Moves the room's newest event.
    func setHead(_ head: Int) {
        server.head = head
    }

    /// Sets what `/state` returns.
    func setState(_ events: [JSONValue]) {
        state = events
    }

    /// Answers the next request of `endpoint` with `answer`.
    func script(_ endpoint: ScriptedEndpoint, _ answer: HomeserverAnswer) {
        scripts[endpoint, default: []].append(answer)
    }

    /// Holds the next `count` requests of `endpoint` until `release(_:)`.
    func hold(_ endpoint: ScriptedEndpoint, count: Int = 1) {
        holds[endpoint, default: 0] += count
    }

    /// Lets every held request of `endpoint` continue.
    func release(_ endpoint: ScriptedEndpoint) {
        let waiting = held.removeValue(forKey: endpoint) ?? []
        for request in waiting {
            request.resume(returning: ())
        }
    }

    /// Returns once `count` requests of `endpoint` have been held, released or not (at once when they have).
    nonisolated func awaitHeld(_ endpoint: ScriptedEndpoint, count: Int) async {
        await heldCount(of: endpoint).wait(atLeast: count)
    }

    /// The count of the requests of `endpoint` held so far.
    private nonisolated func heldCount(of endpoint: ScriptedEndpoint) -> CountWaiters {
        heldCounts.withLock { counts in
            if let existing = counts[endpoint] {
                return existing
            }
            let created = CountWaiters()
            counts[endpoint] = created
            return created
        }
    }

    /// The number of held requests of `endpoint` waiting now.
    func waiting(_ endpoint: ScriptedEndpoint) -> Int {
        held[endpoint]?.count ?? 0
    }

    /// The logged requests of one endpoint.
    func requests(_ endpoint: ScriptedEndpoint) -> [ScriptedRequest] {
        log.filter { $0.endpoint == endpoint }
    }

    /// The JSON of event `index`, as the server serves it.
    nonisolated func eventJSON(_ index: Int, of server: ServerRoom) -> JSONValue {
        let content: JSONValue =
            index == 0
            ? ["creator": "@peer:server.example", "room_version": "10"] : ["msgtype": "m.text", "body": .string("message \(index)")]
        var members: [JSONObject.Member] = [
            JSONObject.Member(key: "event_id", value: .string("$\(server.tag)e\(index)")),
            JSONObject.Member(key: "room_id", value: .string(server.room.rawValue)),
            JSONObject.Member(key: "sender", value: "@peer:server.example"),
            JSONObject.Member(key: "type", value: index == 0 ? "m.room.create" : "m.room.message"),
            JSONObject.Member(key: "origin_server_ts", value: .number(JSONNumber(Int64(1_700_000_000_000 + index)))),
            JSONObject.Member(key: "content", value: content),
        ]
        if index == 0 {
            members.append(JSONObject.Member(key: "state_key", value: ""))
        }
        return .object(JSONObject(members: members))
    }

    /// Sends a request: records it, waits when held, then answers from the script or the room.
    func send<E: Endpoint>(_ endpoint: E, scope: RequestScope, options: SendOptions) async throws(NetworkFailure) -> Received<E.Response> {
        let kind = ScriptedEndpoint(endpoint)
        log.append(ScriptedRequest(endpoint: kind, target: endpoint.target))
        if let count = holds[kind], count > 0 {
            holds[kind] = count - 1
            await TrackedContinuation.wait { (resumer: TrackedResumer<Void, Never>) in
                held[kind, default: []].append(resumer)
                heldCount(of: kind).increment()
            }
        }
        let answer: HomeserverAnswer
        if var queue = scripts[kind], !queue.isEmpty {
            answer = queue.removeFirst()
            scripts[kind] = queue
        } else {
            answer = .body(try respond(to: endpoint))
        }
        switch answer {
        case .body(let value):
            do {
                let response = try E.decode(HTTPResponse(status: 200, body: .memory(value.encoded())))
                return Received(value: response, receivedAt: time.continuousNow, serverDate: .unknown(.notReportedByServer), trace: RequestTrace(id: options.trace, attempt: 1))
            } catch {
                throw .protocolViolation(error)
            }
        case .failure(let failure):
            throw failure
        }
    }

    /// The same as `send`.
    func read<E: ReadEndpoint>(_ endpoint: E, scope: RequestScope, options: ReadOptions) async throws(NetworkFailure) -> Received<E.Response> {
        try await send(endpoint, scope: scope, options: options.base)
    }

    /// The room's answer to `endpoint`.
    private func respond<E: Endpoint>(to endpoint: E) throws(NetworkFailure) -> JSONValue {
        if let page = endpoint as? GetRoomEvents {
            return try messages(page)
        }
        if let context = endpoint as? GetEventContext {
            return try contextAnswer(context)
        }
        if let one = endpoint as? GetOneRoomEvent {
            guard let index = index(of: one.eventId) else {
                throw .rejected(.notFound, status: 404)
            }
            return eventJSON(index, of: server)
        }
        if endpoint is GetRoomState {
            return .array(state)
        }
        throw .rejected(.unrecognized, status: 404)
    }

    /// A `/messages` page.
    private func messages(_ page: GetRoomEvents) throws(NetworkFailure) -> JSONValue {
        guard let fromText = page.from?.rawValue, let from = ServerRoom.position(of: fromText) else {
            throw .rejected(.invalidParam, status: 400)
        }
        let to = page.to.flatMap { ServerRoom.position(of: $0.rawValue) }
        let size = Int(page.limit ?? 10)
        let response: PageResponse
        do {
            response =
                switch page.dir {
                case .b: try server.backwardPage(from: from, to: to, size: size)
                case .f, .unknown: try server.forwardPage(from: from, to: to, size: size)
                }
        } catch {
            throw .localFault(.unclassifiedTransportOutcome)
        }
        let ordered: [Int] =
            switch page.dir {
            case .b: response.indexes.reversed()
            case .f, .unknown: response.indexes
            }
        var members: [JSONObject.Member] = [
            JSONObject.Member(key: "start", value: .string(fromText)),
            JSONObject.Member(key: "chunk", value: .array(ordered.map { eventJSON($0, of: server) })),
        ]
        if case .paginationResponse(let end, _) = response.evidence, let end {
            members.append(JSONObject.Member(key: "end", value: .string(end.rawValue)))
        }
        return .object(JSONObject(members: members))
    }

    /// A `/context` answer.
    private func contextAnswer(_ request: GetEventContext) throws(NetworkFailure) -> JSONValue {
        guard let focus = index(of: request.eventId) else {
            throw .rejected(.notFound, status: 404)
        }
        let half = Int(request.limit ?? 10) / 2
        let response: ContextResponse
        do {
            response = try server.context(around: focus, before: half, after: half)
        } catch {
            throw .localFault(.unclassifiedTransportOutcome)
        }
        let before = response.indexes.filter { $0 < focus }.reversed().map { eventJSON($0, of: server) }
        let after = response.indexes.filter { $0 > focus }.map { eventJSON($0, of: server) }
        var members: [JSONObject.Member] = [
            JSONObject.Member(key: "event", value: eventJSON(focus, of: server)),
            JSONObject.Member(key: "events_before", value: .array(Array(before))),
            JSONObject.Member(key: "events_after", value: .array(after)),
        ]
        if let start = response.edges.start {
            members.append(JSONObject.Member(key: "start", value: .string(start.rawValue)))
        }
        if let end = response.edges.end {
            members.append(JSONObject.Member(key: "end", value: .string(end.rawValue)))
        }
        return .object(JSONObject(members: members))
    }

    /// The position of an event ID of the room, if it is one of its events.
    private func index(of event: EventId) -> Int? {
        let prefix = "$\(server.tag)e"
        guard event.rawValue.hasPrefix(prefix), let index = Int(event.rawValue.dropFirst(prefix.count)), index >= 0, index < server.head else {
            return nil
        }
        return index
    }
}

/// The endpoints the scripted server knows.
enum ScriptedEndpoint: Hashable, Sendable {
    /// `/messages`.
    case messages
    /// `/context`.
    case context
    /// `/event`.
    case event
    /// `/state`.
    case state
    /// `/relations/{eventId}`, the thread fill's form (no `rel_type`, `recurse`), and `/relations/{eventId}/{relType}`.
    case relations
    /// `/threads`.
    case threads
    /// `/timestamp_to_event`.
    case timestamp
    /// Anything else.
    case other

    /// The endpoint of a request.
    init<E: Endpoint>(_ endpoint: E) {
        switch endpoint {
        case is GetRoomEvents: self = .messages
        case is GetEventContext: self = .context
        case is GetOneRoomEvent: self = .event
        case is GetRoomState: self = .state
        case is GetRelatingEvents, is GetRelatingEventsWithRelType: self = .relations
        case is GetThreadRoots: self = .threads
        case is GetEventByTimestamp: self = .timestamp
        default: self = .other
        }
    }
}

/// One logged request.
struct ScriptedRequest: Sendable, Equatable {
    /// The endpoint.
    let endpoint: ScriptedEndpoint
    /// Its path and query.
    let target: String
}

/// A scripted answer.
enum HomeserverAnswer: Sendable {
    /// A 200 with this body.
    case body(JSONValue)
    /// A failure.
    case failure(NetworkFailure)
}
