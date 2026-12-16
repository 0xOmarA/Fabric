package import FabricCore
package import FabricJSON

/// A command, intent or result encoded as a single room ID in a `room` field.
/// Each conformer keeps its own identity for registration and dispatch.
package protocol SingleRoomPayload: JSONCodable {
    /// The only value on the wire.
    var room: RoomId { get }
    /// Construct a payload for the decoded room.
    init(room: RoomId)
}

extension SingleRoomPayload {
    /// Decode the required field with the same validation as other room references.
    package init(json: JSONView) throws(JSONDecodingError) {
        self.init(room: try json.decode(RoomId.self, at: "room"))
    }

    /// The stored representation.
    package func jsonValue() -> JSONValue {
        ["room": room.jsonValue()]
    }
}
