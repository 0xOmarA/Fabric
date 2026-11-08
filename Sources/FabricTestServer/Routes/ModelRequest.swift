import FabricJSON
import FabricAPI
import Foundation

/// A request as the server model's routes read it: the path split into decoded segments after the API prefix, the
/// JSON body and the query, so a route matches an endpoint by its segments and never by string slicing.
struct ModelRequest {
    /// The request as it arrived.
    let request: ServerRequest
    /// The path segments after `/_matrix/client/<version>/`, percent-decoded (`["rooms", "!r:example.org", "send",
    /// "m.room.message", "t1"]`); empty for a path outside the client API.
    let segments: [String]

    /// The request's segments under the client API of version `v3` or `v1`, or `nil` for any other path.
    init?(_ request: ServerRequest) {
        let raw = request.path.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard raw.count >= 4, raw[0].isEmpty, raw[1] == "_matrix", raw[2] == "client", ["v3", "v1"].contains(raw[3])
        else {
            return nil
        }
        var decoded: [String] = []
        for segment in raw.dropFirst(4) {
            guard let text = segment.removingPercentEncoding else {
                return nil
            }
            decoded.append(text)
        }
        self.request = request
        segments = decoded
    }

    /// The method.
    var method: HTTPMethod {
        request.method
    }

    /// The value of the query item `name`.
    func query(_ name: String) -> String? {
        request.queryValue(name)
    }

    /// The body as a JSON value: `notJSON` for an empty body, a file, or bytes that do not parse.
    var json: ModelBody {
        switch request.body.json {
        case .notJSON:
            return .notJSON
        case .parsed(let document):
            do throws(JSONDecodingError) {
                return .value(try document.root.value())
            } catch {
                return .notJSON
            }
        }
    }

    /// The JSON body, or the 400 `M_NOT_JSON` a server answers when it has none.
    func requireJSON() throws(ModelRefusal) -> JSONValue {
        switch json {
        case .value(let value): return value
        case .notJSON: throw .notJSON
        }
    }

    /// Whether the segments are exactly `pattern`, where `nil` entries match any one segment.
    func matches(_ pattern: [String?]) -> Bool {
        segments.count == pattern.count && zip(segments, pattern).allSatisfy { $1 == nil || $0 == $1 }
    }
}

/// A request body read as JSON.
enum ModelBody {
    /// The parsed value.
    case value(JSONValue)
    /// No JSON body.
    case notJSON
}

/// A refusal of the server model: the Matrix error answer a homeserver gives for it.
enum ModelRefusal: Error, Equatable {
    /// 401 `M_MISSING_TOKEN`: the request carries no credential.
    case missingToken
    /// 401 `M_UNKNOWN_TOKEN`: the credential names no live device.
    case unknownToken
    /// 400 `M_NOT_JSON`: the body is not JSON.
    case notJSON
    /// 400 `M_BAD_JSON`: the body lacks a member the endpoint needs.
    case badJSON(String)
    /// 403 `M_FORBIDDEN` with tuwunel's message.
    case forbidden(String)
    /// 404 `M_NOT_FOUND`.
    case notFound(String)
    /// 400 `M_USER_IN_USE`.
    case userInUse
    /// 403 `M_GUEST_ACCESS_FORBIDDEN`: a guest called an operation the spec's list does not give guests.
    case guestAccessForbidden
    /// 400 `M_UNKNOWN` for an argument the model does not serve (an unknown preset).
    case unsupported(String)
    /// 500 `M_UNKNOWN`: a join of a room the server does not hold, which tuwunel answers so because it has no other
    /// server to join through (none is named, and the room's own server, if its ID names one, is itself).
    case noServerToJoinThrough
    /// 500 `M_UNKNOWN`: an event (a send or a state write) for a room the server does not hold, which tuwunel answers
    /// so because it cannot build the event: it knows no forward extremity and no room version for the room.
    case roomNotHeld
    /// 400 `M_UNSUPPORTED_ROOM_VERSION`: a room version the server does not serve, for a new room or an upgrade.
    case unsupportedRoomVersion

    /// The answer a homeserver gives.
    var response: ServerResponse {
        switch self {
        case .missingToken:
            .matrixError(status: 401, errcode: "M_MISSING_TOKEN", message: "M_MISSING_TOKEN: Missing access token.")
        case .unknownToken:
            .matrixError(status: 401, errcode: "M_UNKNOWN_TOKEN", message: "M_UNKNOWN_TOKEN: Unknown access token.")
        case .notJSON:
            .matrixError(status: 400, errcode: "M_NOT_JSON", message: "The body is not JSON.")
        case .badJSON(let reason):
            .matrixError(status: 400, errcode: "M_BAD_JSON", message: reason)
        case .forbidden(let reason):
            .matrixError(status: 403, errcode: "M_FORBIDDEN", message: reason)
        case .notFound(let reason):
            .matrixError(status: 404, errcode: "M_NOT_FOUND", message: reason)
        case .userInUse:
            .matrixError(status: 400, errcode: "M_USER_IN_USE", message: "M_USER_IN_USE: User ID is not available.")
        case .guestAccessForbidden:
            .matrixError(
                status: 403, errcode: "M_GUEST_ACCESS_FORBIDDEN",
                message: "Guest access is not allowed for this operation")
        case .unsupported(let reason):
            .matrixError(status: 400, errcode: "M_UNKNOWN", message: reason)
        case .noServerToJoinThrough:
            .matrixError(status: 500, errcode: "M_UNKNOWN", message: "No server available to assist in joining.")
        case .roomNotHeld:
            .matrixError(
                status: 500, errcode: "M_UNKNOWN",
                message: "cannot create a non-create event in a room with no forward extremities")
        case .unsupportedRoomVersion:
            .matrixError(
                status: 400, errcode: "M_UNSUPPORTED_ROOM_VERSION", message: "This server does not support that room version.")
        }
    }
}
