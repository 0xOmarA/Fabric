internal import FabricAPI
internal import FabricCore
internal import FabricJSON
internal import Synchronization

/// Each person's room tags on a design world (DESIGN.md 5.2 rows 10 and 19: favourites, Low Priority, a user tag and
/// the server-notices room's tag), as tuwunel keeps them under the tags API (`client_config.md`, "Room Tagging"): `GET
/// /user/{userId}/rooms/{roomId}/tags` reads the room's tags, `PUT .../tags/{tag}` sets one with its content (an
/// `order` or none) and `DELETE .../tags/{tag}` removes it; a caller acting for another user is refused with 403
/// `M_FORBIDDEN`, an unknown token with 401 `M_UNKNOWN_TOKEN`. Fabric's shared-document edit reads the tags, writes
/// one and reads back (DC 13.3), so the read-back shows the change.
///
/// A server also writes the tags into the room's `m.tag` account data, which `/sync` carries. The routes cannot write
/// the model's account data from inside the server's critical section, so the corpus publishes `content(of:in:)`
/// through the model's room account-data route once the write is answered (`DesignCorpus.publishTags`).
/// `designCorpusScriptsMatchTuwunel` compares each answer with tuwunel's.
final class DesignTags: Sendable {
    /// The tags of each user's rooms: `{tag: content}`, by user and room.
    private let tags = Mutex<[DesignTagsKey: JSONObject]>([:])

    /// An empty store.
    init() {}

    /// `user`'s `m.tag` content of `room` now: `{"tags": {...}}`.
    func content(of user: String, in room: String) -> JSONValue {
        let held = tags.withLock { $0[DesignTagsKey(user: user, room: room)] } ?? JSONObject()
        return .object(JSONObject(members: [JSONObject.Member(key: "tags", value: .object(held))]))
    }

    /// Whether `user` has tagged `room` with `tag`.
    func has(_ tag: String, user: String, room: String) -> Bool {
        tags.withLock { $0[DesignTagsKey(user: user, room: room)]?[JSONKey(tag)] != nil }
    }

    /// The routes: reads, writes and deletions under `/user/{userId}/rooms/{roomId}/tags`; any other path under
    /// `/user/` passes to the next route.
    func routes(user: @escaping @Sendable (ServerRequest) -> String?) -> [MemoryRoute] {
        let prefix = "/_matrix/client/v3/user/"
        let methods: [HTTPMethod] = [.get, .put, .delete]
        return methods.map { method in
            MemoryRoute("design.tags", serving: RequestPattern(method, pathPrefix: prefix)) { [self] request, _ in
                let segments = (ModelRequest(request)?.segments ?? []).filter { !$0.isEmpty }
                guard segments.count == 5 || segments.count == 6, segments[0] == "user", segments[2] == "rooms", segments[4] == "tags" else {
                    return .pass
                }
                guard let caller = user(request) else {
                    return .answer(.response(.matrixError(status: 401, errcode: "M_UNKNOWN_TOKEN", message: "Unknown access token.")))
                }
                guard caller == segments[1] else {
                    return .answer(.response(.matrixError(status: 403, errcode: "M_FORBIDDEN", message: "You cannot set tags for other users.")))
                }
                let key = DesignTagsKey(user: caller, room: segments[3])
                return .answer(.response(answer(request, key: key, tag: segments.count == 6 ? segments[5] : nil)))
            }
        }
    }

    /// The answer to one tags request on `key`, about `tag` when the path names one.
    private func answer(_ request: ServerRequest, key: DesignTagsKey, tag: String?) -> ServerResponse {
        switch (request.method, tag) {
        case (.get, nil):
            return .ok(content(of: key.user, in: key.room))
        case (.put, let tag?):
            guard case .value(.object(let body)) = ModelRequest(request)?.json else {
                return .matrixError(status: 400, errcode: "M_NOT_JSON", message: "Content not JSON.")
            }
            tags.withLock { $0[key, default: JSONObject()][JSONKey(tag)] = .object(body) }
            return .ok(.object(JSONObject()))
        case (.delete, let tag?):
            tags.withLock { $0[key, default: JSONObject()][JSONKey(tag)] = nil }
            return .ok(.object(JSONObject()))
        default:
            return .matrixError(status: 405, errcode: "M_UNRECOGNIZED", message: "Unrecognized request")
        }
    }
}

/// One user's room.
private struct DesignTagsKey: Hashable, Sendable {
    /// The user ID.
    let user: String
    /// The room ID.
    let room: String
}
