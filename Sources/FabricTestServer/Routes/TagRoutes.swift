import FabricCore
import FabricJSON

/// Room tags, as tuwunel 1.9.3 keeps them (`api/client/tag.rs`): in the room's `m.tag` account data, so Favourites, Low
/// Priority and user tags run on the in-process server and reach every device's `/sync` (DESIGN.md 5.2 row 10).
///
/// - `PUT /user/{userId}/rooms/{roomId}/tags/{tag}` sets the tag with the body's `order` (or none; tuwunel keeps no other
///   member of the body, and reads an `order` written as a string of a number as that number, ruma's `compat-tag-info`)
///   and `DELETE .../tags/{tag}` removes it; each writes the room's whole `m.tag` content
///   (`{"tags": {...}}`, tags in name order) as a room account-data write at a new stream position, a removal of a tag
///   that was never set too, as tuwunel writes it. A body that is not an object, or an `order` that is neither a number
///   nor a string of one, is 400 `M_BAD_JSON`.
/// - `GET /user/{userId}/rooms/{roomId}/tags` answers the room's `{"tags": {...}}`, empty when none was ever set.
/// - tuwunel reads neither the path's user nor the room: every request acts on the caller's own tags of any room ID, a
///   path naming another user too, where the spec asks the token to be authorised for that user. The model follows
///   tuwunel. The room account-data routes (`KeyRoutes.swift`) read and write the same `m.tag`.
extension ModelState {
    /// `PUT /user/{userId}/rooms/{roomId}/tags/{tag}`.
    mutating func putTag(_ tag: String, room: String, _ request: ModelRequest, by device: DeviceRef) throws(ModelRefusal)
        -> ServerResponse
    {
        let body = try request.requireJSON()
        guard case .object = body else {
            throw .badJSON("invalid type: expected a tag info object")
        }
        var info: [ModelMember] = []
        switch body.field("order") {
        case nil, .null?:
            break
        case .number(let order)?:
            info.append(ModelMember("order", .number(order)))
        case .string(let text)?:
            guard let order = try? JSONNumber(text) else {
                throw .badJSON("invalid type: expected f64 for `order`")
            }
            info.append(ModelMember("order", .number(order)))
        default:
            throw .badJSON("invalid type: expected f64 for `order`")
        }
        var tags = self.tags(of: device.user, in: room)
        tags[tag] = .members(info)
        writeTags(tags, of: device.user, in: room)
        return .ok(.members([]))
    }

    /// `DELETE /user/{userId}/rooms/{roomId}/tags/{tag}`.
    mutating func deleteTag(_ tag: String, room: String, by device: DeviceRef) -> ServerResponse {
        var tags = self.tags(of: device.user, in: room)
        tags[tag] = nil
        writeTags(tags, of: device.user, in: room)
        return .ok(.members([]))
    }

    /// `GET /user/{userId}/rooms/{roomId}/tags`.
    func getTags(room: String, by device: DeviceRef) -> ServerResponse {
        .ok(Self.tagContent(tags(of: device.user, in: room)))
    }

    /// `user`'s tags of `room` now: the latest `m.tag` write's `tags`, by tag name.
    private func tags(of user: String, in room: String) -> [String: JSONValue] {
        let written = accountData.last { $0.user == user && $0.room == room && $0.type == "m.tag" }?.content
        var tags: [String: JSONValue] = [:]
        for member in written?.field("tags")?.objectMembers ?? [] {
            tags[member.key.rawValue] = member.value
        }
        return tags
    }

    /// Writes `tags` as `user`'s `m.tag` of `room` at a new stream position.
    private mutating func writeTags(_ tags: [String: JSONValue], of user: String, in room: String) {
        accountData.append(
            AccountDataEntry(user: user, room: room, type: "m.tag", content: Self.tagContent(tags), position: nextPosition()))
    }

    /// The `m.tag` content of `tags`: `{"tags": {...}}` in tag-name order, as tuwunel's map serialises it.
    private static func tagContent(_ tags: [String: JSONValue]) -> JSONValue {
        .members([ModelMember("tags", .members(tags.keys.sorted().map { ModelMember($0, tags[$0] ?? .members([])) }))])
    }
}
