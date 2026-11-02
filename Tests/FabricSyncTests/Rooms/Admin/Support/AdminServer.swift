import FabricAPI
import FabricCore
import FabricJSON
import FabricSync
import Foundation
import Synchronization

/// A homeserver scripted per endpoint type, for the room-administration kinds and the directory reader: a test
/// says what the server answers to a request of one endpoint and reads back every request the code made.
///
/// A request of an endpoint the test scripted nothing for is answered `M_NOT_FOUND`, which is what an unknown
/// state key, alias or document looks like on a real server, unless the test asked for unscripted requests to
/// hang, which keeps the work they belong to in flight while the test looks at what was queued. A hanging request
/// waits at a tracked wait no answer ever ends (`TrackedContinuation`), so an engine whose only work is that request is
/// quiescent on a manual clock; only the cancellation of its task ends it, with `cancelled`, as stopping an engine does.
final class AdminServer: RequestSender {
    /// What the server does with a request.
    enum Reply: Sendable {
        /// Answers 200 with this JSON text.
        case json(String)
        /// Fails with this error.
        case failure(NetworkFailure)
        /// Never answers; the request ends only when its task is cancelled, parked at a tracked wait until then.
        case hang
    }

    /// The script and the log.
    private let state = Mutex(AdminServerState())

    /// A server that answers everything `M_NOT_FOUND`.
    init() {}

    /// Makes every request of an endpoint the test scripted nothing for hang instead of answering `M_NOT_FOUND`.
    func hangUnscripted() {
        state.withLock { $0.unscripted = .hang }
    }

    /// Answers every request of endpoint type `type` by calling `handler` with it; later scripts of the same type
    /// replace earlier ones.
    func script<E: Endpoint>(_ type: E.Type, _ handler: @escaping @Sendable (E) -> Reply) {
        state.withLock { $0.handlers[ObjectIdentifier(type)] = { endpoint in (endpoint as? E).map(handler) ?? .failure(.cancelled) } }
    }

    /// Answers every request of endpoint type `type` with `reply`.
    func script<E: Endpoint>(_ type: E.Type, always reply: Reply) {
        script(type) { _ in reply }
    }

    /// Answers the next requests of `type` with `replies` in order, then with `rest`.
    func script<E: Endpoint>(_ type: E.Type, first replies: [Reply], then rest: Reply) {
        let queue = Mutex(replies)
        script(type) { _ in queue.withLock { $0.isEmpty ? rest : $0.removeFirst() } }
    }

    /// How many requests of endpoint type `type` were made.
    func count(of type: (some Endpoint).Type) -> Int {
        state.withLock { $0.log.filter { $0.type == ObjectIdentifier(type) }.count }
    }

    /// The request bodies of endpoint type `type`, as JSON text, in order.
    func bodies(of type: (some Endpoint).Type) -> [String] {
        state.withLock { $0.log.filter { $0.type == ObjectIdentifier(type) }.map(\.body) }
    }

    /// The options of the reads of endpoint type `type`, in order.
    func readOptions(of type: (some Endpoint).Type) -> [ReadOptions] {
        state.withLock { $0.reads.filter { $0.type == ObjectIdentifier(type) }.map(\.options) }
    }

    /// The scopes the requests of endpoint type `type` went out under, in order.
    func scopes(of type: (some Endpoint).Type) -> [RequestScope] {
        state.withLock { $0.scopes.filter { $0.type == ObjectIdentifier(type) }.map(\.scope) }
    }

    /// Answers a request from the script.
    func send<E: Endpoint>(_ endpoint: E, scope: RequestScope, options: SendOptions) async throws(NetworkFailure) -> Received<E.Response> {
        state.withLock { $0.scopes.append(LoggedScope(type: ObjectIdentifier(E.self), scope: scope)) }
        return try await answer(endpoint, trace: options.trace)
    }

    /// Answers a read from the script.
    func read<E: ReadEndpoint>(_ endpoint: E, scope: RequestScope, options: ReadOptions) async throws(NetworkFailure) -> Received<E.Response> {
        state.withLock {
            $0.reads.append(LoggedRead(type: ObjectIdentifier(E.self), options: options))
            $0.scopes.append(LoggedScope(type: ObjectIdentifier(E.self), scope: scope))
        }
        return try await answer(endpoint, trace: options.base.trace)
    }

    /// Records the request and applies the script.
    private func answer<E: Endpoint>(_ endpoint: E, trace: TraceID) async throws(NetworkFailure) -> Received<E.Response> {
        let body: String
        switch endpoint.body {
        case .json(let json): body = String(decoding: json.bytes, as: UTF8.self)
        case .none, .form, .file: body = ""
        }
        let dispatch = state.withLock { state -> Dispatch in
            state.log.append(LoggedRequest(type: ObjectIdentifier(E.self), body: body))
            return Dispatch(handler: state.handlers[ObjectIdentifier(E.self)], fallback: state.unscripted)
        }
        switch dispatch.handler?(endpoint) ?? dispatch.fallback {
        case .failure(let failure):
            throw failure
        case .hang:
            await Self.parkUntilCancelled()
            throw .cancelled
        case .json(let text):
            let value: E.Response
            do throws(ResponseDecodingError) {
                value = try E.decode(HTTPResponse(status: 200, body: .memory(Array(text.utf8))))
            } catch {
                throw .protocolViolation(error)
            }
            return Received(value: value, receivedAt: .now, serverDate: .unknown(.notReportedByServer), trace: RequestTrace(id: trace, attempt: 1))
        }
    }
}

extension AdminServer {
    /// Parks the calling task at a tracked wait that only its cancellation ends: a request the server never answers.
    /// A cancellation that came before the wait was registered ends it at once.
    fileprivate static func parkUntilCancelled() async {
        let hang = Mutex(HangState.waiting)
        await withTaskCancellationHandler {
            await TrackedContinuation.wait { (resumer: TrackedResumer<Void, Never>) in
                let cancelled = hang.withLock { state -> Bool in
                    switch state {
                    case .cancelled:
                        return true
                    case .waiting, .parked:
                        state = .parked(resumer)
                        return false
                    }
                }
                if cancelled {
                    resumer.resume(returning: ())
                }
            }
        } onCancel: {
            let parked = hang.withLock { state -> TrackedResumer<Void, Never>? in
                defer { state = .cancelled }
                guard case .parked(let resumer) = state else {
                    return nil
                }
                return resumer
            }
            parked?.resume(returning: ())
        }
    }
}

/// Where a hanging request stands.
private enum HangState: Sendable {
    /// The wait is not registered yet.
    case waiting
    /// The request is parked; this resumer ends it.
    case parked(TrackedResumer<Void, Never>)
    /// The request's task was cancelled.
    case cancelled
}

/// The script and the log of an `AdminServer`.
private struct AdminServerState: Sendable {
    /// The handler of each endpoint type.
    var handlers: [ObjectIdentifier: @Sendable (Any) -> AdminServer.Reply] = [:]
    /// Every request made.
    var log: [LoggedRequest] = []
    /// The options of every read.
    var reads: [LoggedRead] = []
    /// The scope of every request.
    var scopes: [LoggedScope] = []
    /// What a request of an unscripted endpoint gets.
    var unscripted = AdminServer.Reply.failure(.rejected(.notFound, status: 404))
}

/// One request made of the server.
private struct LoggedRequest: Sendable {
    /// Its endpoint type.
    let type: ObjectIdentifier
    /// Its JSON body, empty when it had none.
    let body: String
}

/// How one request is answered: by its endpoint's handler, or by the fallback of unscripted endpoints.
private struct Dispatch {
    /// The endpoint's handler, when the test scripted one.
    let handler: (@Sendable (Any) -> AdminServer.Reply)?
    /// What an unscripted endpoint gets.
    let fallback: AdminServer.Reply
}

/// The options of one read.
private struct LoggedRead: Sendable {
    /// Its endpoint type.
    let type: ObjectIdentifier
    /// The options it was issued with.
    let options: ReadOptions
}

/// The scope of one request.
private struct LoggedScope: Sendable {
    /// Its endpoint type.
    let type: ObjectIdentifier
    /// The scope it went out under.
    let scope: RequestScope
}
