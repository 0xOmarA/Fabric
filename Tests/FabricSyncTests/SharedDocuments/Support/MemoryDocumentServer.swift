import FabricAPI
import FabricCore
import FabricJSON
import Foundation
import Synchronization

/// A homeserver holding whole documents by request path: `GET` answers the stored object or 404
/// `M_NOT_FOUND`, `PUT` replaces it and answers an event ID (which state writes return and account-data
/// writes ignore), and every request is logged as `METHOD path`.
///
/// It stands in for the server's account-data and state endpoints, which store and return whole values; the
/// protocol behaviour itself is checked against tuwunel in the integration suite. Two faults of the wire are scripted
/// per path, both inside the request, so no test waits for them: a `PUT` whose response is lost after the server stored
/// it (`loseResponses(ofPutsAt:count:)`), and another device's whole-value write that lands right after a `PUT` was
/// stored and before it is answered (`overwriteAfterNextPut(at:with:)`), which is the window between a write and its
/// read-back.
final class MemoryDocumentServer: RequestSender {
    /// The documents and the log.
    private let state = Mutex(DocumentServerState())

    /// An empty server.
    init() {}

    /// Stores `document` at `path` as another device would.
    func store(_ document: JSONObject, at path: String) {
        state.withLock { $0.documents[path] = document }
    }

    /// The document at `path`.
    func document(at path: String) -> JSONObject? {
        state.withLock { $0.documents[path] }
    }

    /// Stores the next `count` `PUT`s at `path` and then loses their responses: the caller sees an unknown outcome
    /// (`connectionLostAfterSend`) although the write landed.
    func loseResponses(ofPutsAt path: String, count: Int) {
        state.withLock { $0.lostResponses[path, default: 0] += count }
    }

    /// Replaces the document at `path` with `document` right after the next `PUT` there was stored and before it is
    /// answered, as another device's whole-value write from a copy it read earlier lands between a write and its
    /// read-back; `overwrites` records what the server held after each such write.
    func overwriteAfterNextPut(at path: String, with document: JSONObject) {
        state.withLock { $0.overwrites[path] = document }
    }

    /// While true, every `PUT` is refused with 403 `M_FORBIDDEN` and stores nothing: a server that does not let the account
    /// write its documents.
    var refusesWrites: Bool {
        get { state.withLock { $0.refusesWrites } }
        set { state.withLock { $0.refusesWrites = newValue } }
    }

    /// The documents the server held right after each scripted overwrite, oldest first.
    var overwritten: [JSONObject] {
        state.withLock { $0.overwritten }
    }

    /// The requests received, as `METHOD path`, oldest first.
    var requests: [String] {
        state.withLock { $0.requests }
    }

    /// Answers one request from the stored documents.
    func send<E: Endpoint>(_ endpoint: E, scope: RequestScope, options: SendOptions) async throws(NetworkFailure) -> Received<E.Response> {
        let path = endpoint.target.removingPercentEncoding ?? endpoint.target
        let answer: DocumentAnswer = state.withLock { state in
            state.requests.append("\(E.method.rawValue) \(path)")
            switch (E.method, endpoint.body) {
            case (.put, .json(let encoded)):
                guard !state.refusesWrites else {
                    return .forbidden
                }
                guard let root = try? JSONDocument.parse(encoded.bytes).root, let object = try? JSONObject(json: root) else {
                    return .notFound
                }
                state.documents[path] = object
                if let foreign = state.overwrites.removeValue(forKey: path) {
                    state.documents[path] = foreign
                    state.overwritten.append(foreign)
                }
                if state.lostResponses[path, default: 0] > 0 {
                    state.lostResponses[path, default: 0] -= 1
                    return .lost
                }
                return .object(JSONObject(members: [JSONObject.Member(key: "event_id", value: .string("$put\(state.requests.count)"))]))
            case (.get, _):
                return state.documents[path].map(DocumentAnswer.object) ?? .notFound
            case (.put, _), (.post, _), (.delete, _):
                return .notFound
            }
        }
        let object: JSONObject
        switch answer {
        case .object(let found): object = found
        case .notFound: throw .rejected(.notFound, status: 404)
        case .forbidden: throw .rejected(.forbidden, status: 403)
        case .lost: throw .outcomeUnknown(.connectionLostAfterSend)
        }
        let value: E.Response
        do throws(ResponseDecodingError) {
            value = try E.decode(HTTPResponse(status: 200, body: .memory(JSONValue.object(object).encoded())))
        } catch {
            throw .protocolViolation(error)
        }
        return Received(value: value, receivedAt: .now, serverDate: .unknown(.notReportedByServer), trace: RequestTrace(id: options.trace, attempt: 1))
    }

    /// Reads go through `send`.
    func read<E: ReadEndpoint>(_ endpoint: E, scope: RequestScope, options: ReadOptions) async throws(NetworkFailure) -> Received<E.Response> {
        try await send(endpoint, scope: scope, options: options.base)
    }
}

/// The server's documents and log.
private struct DocumentServerState {
    /// Documents by decoded request path.
    var documents: [String: JSONObject] = [:]
    /// `METHOD path` of every request.
    var requests: [String] = []
    /// How many more `PUT`s at each path lose their responses after landing.
    var lostResponses: [String: Int] = [:]
    /// The foreign document that replaces the next `PUT` at each path.
    var overwrites: [String: JSONObject] = [:]
    /// What the server held after each overwrite.
    var overwritten: [JSONObject] = []
    /// Whether every `PUT` is refused.
    var refusesWrites = false
}

/// What the server makes of one request.
private enum DocumentAnswer {
    /// A 200 answer of this object.
    case object(JSONObject)
    /// 403 `M_FORBIDDEN`.
    case forbidden
    /// 404 `M_NOT_FOUND`.
    case notFound
    /// The write landed and its response was lost.
    case lost
}
