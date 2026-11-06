import FabricAPI
import FabricCore
import FabricJSON
import FabricNet
import FabricTestServer
import Foundation
import Synchronization

/// Which wire a scene's process sends through.
enum SceneWireChoice: Sendable {
    /// The held wire: every request is counted and held until a script answers it or the test fails it.
    case held
    /// An in-process homeserver: every request waits until the test (or a standing answer) answers it.
    case homeserver
}

/// The wire a scene's process sends through, with what the test drives it by.
enum SceneWire: Sendable {
    /// The held wire.
    case held(HeldTransport)
    /// The in-process homeserver.
    case homeserver(MemoryHomeserver)
}

/// Why `settle(until:)` stopped waiting.
enum SceneEvent: Sendable {
    /// Something woke it: a frame asked for, a milestone, a request leaving or answered, an observed change.
    case woken
    /// The composition came to rest.
    case resting
    /// The test was cancelled.
    case cancelled
}

/// The scene's wire to its `MemoryHomeserver`: FabricNet's real coordinator, request building and classification
/// over the in-process server, as `MemoryTransport` of FabricTestDoubles does for other compositions (this target links
/// only the server). Every request goes to the scene's one server, whatever host its account names, and the scene's wake
/// is notified when a request arrives and when its answer was handed to the process, so `settle` sees both.
///
/// A request the server parks waits on `net.exchange` until the test answers it: that external wait is one only the
/// test ends (`parkedExchange`), so a scene with parked requests is still at rest. An answer is handed over on the
/// thread that answered (the test's, a route's, the server clock's timer) before `answer` returns, so no answer is ever
/// on its way unseen.
///
/// ```swift
/// let scene = try AppScene(wire: .homeserver)
/// _ = await scene.server.awaitRequest(.sync)
/// ```
final class SceneHomeserverWire: HTTPTransport {
    /// The external wait of a request in flight: FabricNet's exchange wait.
    nonisolated static let parkedExchange = "net.exchange"
    /// The server.
    private let server: MemoryHomeserver
    /// The scene's wake.
    private let wake: WakeSignal

    /// A wire to `server` waking `wake` at each arrival and answer.
    init(server: MemoryHomeserver, wake: WakeSignal) {
        self.server = server
        self.wake = wake
    }

    /// Hands the request to the server and reports the reply to `observer`; the handle withdraws it.
    func start(_ request: TransportRequest, observer: any TransportObserver) -> any TransportHandle {
        let ticket = server.issueTicket()
        let destination = request.destination
        let wake = wake
        server.receive(Self.serverRequest(request), ticket: ticket) { reply in
            Self.report(reply, destination: destination, to: observer)
            wake.notify()
        }
        wake.notify()
        let server = server
        return SceneExchangeHandle(withdraw: { server.withdraw(ticket) })
    }

    /// Nothing is pooled.
    func flushConnections() async {}

    /// The request as the server reads it.
    private static func serverRequest(_ request: TransportRequest) -> ServerRequest {
        let items = URLComponents(url: request.url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let body: ServerRequestBody =
            switch request.body {
            case .none: .empty
            case .bytes(let bytes): .bytes(bytes)
            case .file(let staged): .file(staged)
            }
        let caller: ServerCaller =
            switch request.authorization {
            case .bearer(let token): .bearer(token)
            case .identityBearer, .none: .anonymous
            }
        return ServerRequest(
            request.method, request.url.path(percentEncoded: true),
            query: items.map { QueryItem(name: $0.name, value: $0.value ?? "") }, body: body, caller: caller)
    }

    /// Reports `reply` to `observer` as a URL-loading exchange ends.
    private static func report(_ reply: ServerReply, destination: BodyDestination, to observer: any TransportObserver) {
        switch reply {
        case .answered(let response):
            observer.transportReceivedHead()
            if !response.body.isEmpty {
                observer.transportReceived(byteCount: response.body.count)
            }
            observer.transportFinished(completion(of: response, destination: destination))
        case .failed(.notConnected):
            observer.transportFinished(.failed(.notConnectedToInternet, .notStarted))
        case .failed(.connectionLost):
            observer.transportFinished(.failed(.networkConnectionLost, .started))
        case .failed(.timedOut):
            observer.transportFinished(.failed(.timedOut, .started))
        case .refused(.cancelled):
            observer.transportFinished(.cancelled(.started))
        case .refused(.callerDead):
            observer.transportFinished(.cancelled(.notStarted))
        }
    }

    /// The completion of an answer: a download's 2xx body written to its file, every other body in memory.
    private static func completion(of response: DeliveredAnswer, destination: BodyDestination) -> TransportCompletion {
        guard case .file(let plan) = destination else {
            return .response(TransportResponse(status: response.status, headers: response.headers, body: .memory(response.body)))
        }
        plan.head.record(ResponseHead(status: response.status, headers: response.headers))
        guard (200..<300).contains(response.status) else {
            return .response(TransportResponse(status: response.status, headers: response.headers, body: .memory(response.body)))
        }
        do {
            try Data(response.body).write(to: plan.url)
            return .response(
                TransportResponse(status: response.status, headers: response.headers, body: .source(try FileByteSource(url: plan.url))))
        } catch {
            return .failed(.destinationUnwritable, .started)
        }
    }
}

/// Withdraws one exchange's request from the scene's server; harmless once the request was answered.
private struct SceneExchangeHandle: TransportHandle {
    /// Withdraws the request.
    let withdraw: @Sendable () -> Void

    /// Withdraws the request.
    func cancel() {
        withdraw()
    }
}

/// How a scene's wait for events ended.
enum SceneWaitEnd: Sendable {
    /// The condition held.
    case held
    /// The scene came to rest with the condition false.
    case resting
    /// The composition was at rest but for a frame source that kept asking for frames, `frames` of them in a row, and
    /// the condition never held: a client that asks for a frame at every frame would otherwise keep the wait running
    /// frames forever.
    case framingAtRest(frames: Int)
    /// The test was cancelled.
    case cancelled
}

/// How a scene's `settle` ended: the condition held, the test was cancelled, or the wait failed, in one of three ways.
enum SceneSettleEnd: Sendable, Equatable {
    /// The condition held.
    case held
    /// The test was cancelled.
    case cancelled
    /// The composition was at rest but for a frame source that kept asking for frames, `frames` of them in a row.
    case framingAtRest(frames: Int)
    /// The scene came to rest with the condition false and no deadline within the rest patience: nothing more happens
    /// without the test.
    case resting
    /// The scene passed this many deadlines at rest, each within the patience, and the condition still did not hold: a
    /// timer that keeps re-arming at once.
    case passedDeadlines(Int)
}

/// The wire's request count at each milestone, recorded as the milestone is: "no request before the first frame" is
/// the count when `firstFrame` was recorded, whatever ran between that and the test's next look.
final class RequestsAtMilestones: Sendable {
    /// The counts by milestone kind, the first recording of each kind kept.
    private let counts = Mutex<[String: Int]>([:])

    /// Nothing recorded.
    init() {}

    /// Records `requests` for `kind` unless that kind was recorded already.
    func record(_ kind: String, requests: Int) {
        counts.withLock { counts in
            if counts[kind] == nil {
                counts[kind] = requests
            }
        }
    }

    /// The count when the first milestone of `kind` was recorded; absent before it.
    func requests(at kind: String) -> Int? {
        counts.withLock { $0[kind] }
    }
}

/// The SQLite statements each milestone found run since the scene's launch began, by SQL text with their runs and
/// steps, recorded as the milestone is (ES-B1, CR-W13-145): the statements a launch runs before its first frame are the
/// census's `sqlite.runs` tally when `firstFrame` was recorded, whatever ran between that and the test's next look.
final class StatementRunsAtMilestones: Sendable {
    /// The runs by milestone kind, the first recording of each kind kept.
    private let runs = Mutex<[String: [String: RunCount]]>([:])

    /// Nothing recorded.
    init() {}

    /// Records `statements` for `kind` unless that kind was recorded already.
    func record(_ kind: String, statements: [String: RunCount]) {
        runs.withLock { runs in
            if runs[kind] == nil {
                runs[kind] = statements
            }
        }
    }

    /// The statements run when the first milestone of `kind` was recorded; absent before it.
    func statements(at kind: String) -> [String: RunCount]? {
        runs.withLock { $0[kind] }
    }
}
