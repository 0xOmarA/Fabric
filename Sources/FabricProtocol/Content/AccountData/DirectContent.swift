package import FabricCore
package import FabricJSON

/// The content of an `m.direct` account-data event: which rooms are direct chats with which user.
///
/// A member whose key is not a user ID or whose value is not a list of room IDs is not an entry; it stays
/// in `extensions`, so the event re-encodes as received and one bad member never hides the others.
package struct DirectContent: JSONCodable, Sendable, Hashable {
    /// The users with direct chats, in the order the event lists them.
    package var chats: [DirectChats]
    /// Members that are not valid entries, kept verbatim.
    package var extensions: JSONObject

    /// A direct-chat map.
    package init(chats: [DirectChats], extensions: JSONObject = JSONObject()) {
        self.chats = chats
        self.extensions = extensions
    }

    /// Decodes the map member by member.
    package init(json: JSONView) throws(JSONDecodingError) {
        var chats: [DirectChats] = []
        var leftover: [JSONObject.Member] = []
        for member in try json.members() {
            if let userId = try? UserId(member.key.rawValue), let roomIds = try? member.value.decode([RoomId].self) {
                chats.append(DirectChats(userId: userId, roomIds: roomIds))
            } else {
                leftover.append(JSONObject.Member(key: member.key, value: try member.value.value()))
            }
        }
        self.chats = chats
        extensions = JSONObject(members: leftover)
    }

    /// Encodes the direct-chat map.
    package func jsonValue() -> JSONValue {
        var writer = ContentWriter()
        for entry in chats {
            writer.write(JSONKey(entry.userId.rawValue), entry.roomIds)
        }
        return writer.finish(extensions: extensions)
    }
}

/// The direct-chat rooms with one user.
package struct DirectChats: Sendable, Hashable {
    /// The other user of the chats.
    package var userId: UserId
    /// The rooms that are direct chats with `userId`.
    package var roomIds: [RoomId]

    /// The chats with one user.
    package init(userId: UserId, roomIds: [RoomId]) {
        self.userId = userId
        self.roomIds = roomIds
    }
}
