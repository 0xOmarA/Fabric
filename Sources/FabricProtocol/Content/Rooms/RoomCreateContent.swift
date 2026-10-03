package import FabricCore
package import FabricJSON

/// The content of an `m.room.create` state event.
///
/// Every member is lenient: the event is the root of a room's state and one odd member must not make the
/// room unreadable. `roomVersion` absent means version 1; the room-version rules interpret that.
package struct RoomCreateContent: JSONCodable, Sendable, Hashable {
    /// The creator in room versions 1 to 10; absent from version 11.
    package var creator: UserId?
    /// `m.federate`; `true` when absent.
    package var federate: Bool?
    /// The room version; version 1 when absent.
    package var roomVersion: RoomVersionId?
    /// The room this one replaces.
    package var predecessor: RoomPredecessor?
    /// Extra creators with creator privilege, from version 12.
    package var additionalCreators: [UserId]?
    /// The room type, such as `m.space`.
    package var roomType: RoomType?
    /// Members this type does not model, kept verbatim.
    package var extensions: JSONObject

    /// A create content.
    package init(
        creator: UserId? = nil,
        federate: Bool? = nil,
        roomVersion: RoomVersionId? = nil,
        predecessor: RoomPredecessor? = nil,
        additionalCreators: [UserId]? = nil,
        roomType: RoomType? = nil,
        extensions: JSONObject = JSONObject()
    ) {
        self.creator = creator
        self.federate = federate
        self.roomVersion = roomVersion
        self.predecessor = predecessor
        self.additionalCreators = additionalCreators
        self.roomType = roomType
        self.extensions = extensions
    }

    /// Decodes a create content; a mistyped member is left in the extensions and counts as absent.
    package init(json: JSONView) throws(JSONDecodingError) {
        var fields = try ContentFields(json)
        creator = fields.lenient("creator", as: UserId.self)
        federate = fields.lenient("m.federate", as: Bool.self)
        roomVersion = fields.lenient("room_version", as: RoomVersionId.self)
        predecessor = fields.lenient("predecessor", as: RoomPredecessor.self)
        additionalCreators = fields.lenient("additional_creators", as: [UserId].self)
        roomType = fields.lenient("type", as: RoomType.self)
        extensions = try fields.extensions()
    }

    /// Encodes the create content.
    package func jsonValue() -> JSONValue {
        var writer = ContentWriter()
        writer.writeIfPresent("creator", creator)
        writer.writeIfPresent("m.federate", federate)
        writer.writeIfPresent("room_version", roomVersion)
        writer.writeIfPresent("predecessor", predecessor)
        writer.writeIfPresent("additional_creators", additionalCreators)
        writer.writeIfPresent("type", roomType)
        return writer.finish(extensions: extensions)
    }
}

/// The `predecessor` of an upgraded room.
package struct RoomPredecessor: JSONCodable, Sendable, Hashable {
    /// The old room.
    package var roomId: RoomId
    /// The last event of the old room; removed in later spec versions.
    package var eventId: EventId?
    /// Members this type does not model, kept verbatim.
    package var extensions: JSONObject

    /// A predecessor.
    package init(roomId: RoomId, eventId: EventId? = nil, extensions: JSONObject = JSONObject()) {
        self.roomId = roomId
        self.eventId = eventId
        self.extensions = extensions
    }

    /// Decodes a predecessor; `room_id` is required.
    package init(json: JSONView) throws(JSONDecodingError) {
        var fields = try ContentFields(json)
        roomId = try fields.required("room_id", as: RoomId.self)
        eventId = fields.lenient("event_id", as: EventId.self)
        extensions = try fields.extensions()
    }

    /// Encodes the predecessor.
    package func jsonValue() -> JSONValue {
        var writer = ContentWriter()
        writer.write("room_id", roomId)
        writer.writeIfPresent("event_id", eventId)
        return writer.finish(extensions: extensions)
    }
}

/// The `type` of a room.
package enum RoomType: OpenStringEnum {
    /// `m.space`: a space.
    case space
    /// A room type Fabric does not know.
    case unknown(String)

    /// The known room types.
    package static var knownCases: [RoomType] { [.space] }

    /// The wire value.
    package var wireValue: String {
        switch self {
        case .space: "m.space"
        case .unknown(let value): value
        }
    }
}
