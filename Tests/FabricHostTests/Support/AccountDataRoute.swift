import FabricAPI
import FabricJSON
import FabricTestServer
import Foundation
import Synchronization

/// The account data and room tags a homeserver keeps (client-server API "Client Config" and "Room Tagging"), as a
/// stateful route of a `MemoryHomeserver`: a `PUT` of a global or room account-data document keeps it and a `GET`
/// answers the one kept, or 404 `M_NOT_FOUND` before any; a `PUT` of a room tag keeps it and a `GET` of the room's tags
/// answers every tag kept. The shared-document editor reads back what it wrote (DC 13.2's `verify` step), so a test
/// that counts the writes of one edit needs a server that keeps them: a server answering 404 to every read makes the
/// editor write again until its rounds run out.
///
/// ```swift
/// let documents = AccountDataRoute.install(on: host.server)
/// // ... the owner runs one sync.editSharedDocument
/// #expect(documents.document(at: path)?[member: "recent_emoji"] != nil)
/// ```
final class AccountDataRoute: Sendable {
    /// Where every path this route serves starts.
    private static let prefix = "/_matrix/client/v3/user/"

    /// The account-data documents kept, by request path.
    private let documents = Mutex<[String: JSONValue]>([:])
    /// The tags kept, by the path of the room's tags and then by tag name.
    private let tags = Mutex<[String: [String: JSONValue]]>([:])

    /// Nothing kept yet; only `install(on:)` makes one.
    private init() {}

    /// A route keeping nothing yet, added to `server` after its existing routes.
    static func install(on server: MemoryHomeserver) -> AccountDataRoute {
        let route = AccountDataRoute()
        server.addRoute(MemoryRoute("test.accountData", serving: RequestPattern(.get, pathPrefix: prefix)) { request, _ in route.respond(to: request) })
        server.addRoute(MemoryRoute("test.accountData", serving: RequestPattern(.put, pathPrefix: prefix)) { request, _ in route.respond(to: request) })
        return route
    }

    /// The document kept at `path` (the request path, percent-encoded as the client sends it), `nil` before a `PUT`.
    func document(at path: String) -> JSONValue? {
        documents.withLock { $0[path] }
    }

    /// The tag names kept for the room whose tags live at `path`, sorted.
    func tagNames(at path: String) -> [String] {
        tags.withLock { ($0[path] ?? [:]).keys.sorted() }
    }

    /// The answer to `request`, or `.pass` for a path of another endpoint.
    private func respond(to request: ServerRequest) -> RouteReply {
        let segments = request.path.dropFirst(Self.prefix.count).split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        switch (request.method, segments.count) {
        case (.get, 3) where segments[1] == "account_data", (.get, 5) where segments[1] == "rooms" && segments[3] == "account_data":
            guard let document = document(at: request.path) else {
                return .answer(.response(.matrixError(status: 404, errcode: "M_NOT_FOUND", message: "Account data not found")))
            }
            return .answer(.response(.ok(document)))
        case (.put, 3) where segments[1] == "account_data", (.put, 5) where segments[1] == "rooms" && segments[3] == "account_data":
            guard let body = Self.body(of: request) else {
                return .answer(.response(.matrixError(status: 400, errcode: "M_NOT_JSON", message: "Content not JSON.")))
            }
            documents.withLock { $0[request.path] = body }
            return .answer(.response(.ok([:])))
        case (.get, 4) where segments[1] == "rooms" && segments[3] == "tags":
            let kept = tags.withLock { $0[request.path] ?? [:] }
            let members = kept.keys.sorted().map { JSONObject.Member(key: JSONKey($0), value: kept[$0] ?? .null) }
            return .answer(.response(.ok(["tags": .object(JSONObject(members: members))])))
        case (.put, 5) where segments[1] == "rooms" && segments[3] == "tags":
            guard let body = Self.body(of: request) else {
                return .answer(.response(.matrixError(status: 400, errcode: "M_NOT_JSON", message: "Content not JSON.")))
            }
            let room = request.path.dropLast(segments[4].count + 1)
            let name = segments[4].removingPercentEncoding ?? segments[4]
            tags.withLock { $0[String(room), default: [:]][name] = body }
            return .answer(.response(.ok([:])))
        default:
            return .pass
        }
    }

    /// The JSON body of `request`, `nil` when it has none or it does not parse.
    private static func body(of request: ServerRequest) -> JSONValue? {
        guard case .bytes(let bytes) = request.body else {
            return nil
        }
        return try? JSONDocument.parse(bytes).root.value()
    }
}
