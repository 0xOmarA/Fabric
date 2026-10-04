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
/// protocol behaviour itself is checked against tuwunel in the integration suite.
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

    /// The requests received, as `METHOD path`, oldest first.
    var requests: [String] {
        state.withLock { $0.requests }
    }

    /// Answers one request from the stored documents.
    func send<E: Endpoint>(_ endpoint: E, scope: RequestScope, options: SendOptions) async throws(NetworkFailure) -> Received<E.Response> {
        let path = endpoint.target.removingPercentEncoding ?? endpoint.target
        let answer: JSONObject? = state.withLock { state in
            state.requests.append("\(E.method.rawValue) \(path)")
            switch (E.method, endpoint.body) {
            case (.put, .json(let encoded)):
                guard let root = try? JSONDocument.parse(encoded.bytes).root, let object = try? JSONObject(json: root) else {
                    return nil
                }
                state.documents[path] = object
                return JSONObject(members: [JSONObject.Member(key: "event_id", value: .string("$put\(state.requests.count)"))])
            case (.get, _):
                return state.documents[path]
            case (.put, _), (.post, _), (.delete, _):
                return nil
            }
        }
        guard let answer else {
            throw .rejected(.notFound, status: 404)
        }
        let value: E.Response
        do throws(ResponseDecodingError) {
            value = try E.decode(HTTPResponse(status: 200, body: .memory(JSONValue.object(answer).encoded())))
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
}
