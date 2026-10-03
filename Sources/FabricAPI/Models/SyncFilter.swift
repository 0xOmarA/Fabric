package import FabricJSON
import FabricProtocol

/// A JSON object defined by the specification (SyncFilter).
package struct SyncFilter: JSONCodable, Equatable {
    /// List of event fields to include. If this list is absent then all fields are included. The entries are
    /// dot-separated paths for each property to include. So ['content.body'] will include the body field of
    /// the content object. A server may include more fields than were requested.
    package let eventFields: [String]?

    /// The format to use for events. client will return the events in a format suitable for clients.
    /// federation will return the raw event as received over federation. The default is client.
    package let eventFormat: SyncFilterEventFormat?

    /// The presence updates to include.
    package let presence: SyncFilterPresence?

    /// The user account data that isn't associated with rooms to include.
    package let accountData: SyncFilterAccountData?

    /// Filters to be applied to room data.
    package let room: SyncFilterRoom?

    /// Members the specification does not define here, kept verbatim so re-encoding loses nothing.
    package let extensions: JSONObject

    /// Creates the value; optional members default to absent.
    package init(
        eventFields: [String]? = nil,
        eventFormat: SyncFilterEventFormat? = nil,
        presence: SyncFilterPresence? = nil,
        accountData: SyncFilterAccountData? = nil,
        room: SyncFilterRoom? = nil,
        extensions: JSONObject = JSONObject()
    ) {
        self.eventFields = eventFields
        self.eventFormat = eventFormat
        self.presence = presence
        self.accountData = accountData
        self.room = room
        self.extensions = extensions
    }

    /// Decodes the object, keeping unmodelled members in `extensions`.
    package init(json: JSONView) throws(JSONDecodingError) {
        eventFields = try json.decodeOptional([String].self, at: "event_fields")
        eventFormat = try json.decodeOptional(SyncFilterEventFormat.self, at: "event_format")
        presence = try json.decodeOptional(SyncFilterPresence.self, at: "presence")
        accountData = try json.decodeOptional(SyncFilterAccountData.self, at: "account_data")
        room = try json.decodeOptional(SyncFilterRoom.self, at: "room")
        extensions = try json.unmodelledMembers(except: Self.modelledKeys)
    }

    /// Encodes the modelled members in specification order, then the extensions.
    package func jsonValue() -> JSONValue {
        JSONObject.assembled(
            [
                eventFields.map { JSONObject.Member(key: "event_fields", value: $0.jsonValue()) },
                eventFormat.map { JSONObject.Member(key: "event_format", value: $0.jsonValue()) },
                presence.map { JSONObject.Member(key: "presence", value: $0.jsonValue()) },
                accountData.map { JSONObject.Member(key: "account_data", value: $0.jsonValue()) },
                room.map { JSONObject.Member(key: "room", value: $0.jsonValue()) },
            ], extensions: extensions)
    }

    /// The keys this model reads; every other member lands in `extensions`.
    private static let modelledKeys: Set<JSONKey> = ["event_fields", "event_format", "presence", "account_data", "room"]
}
