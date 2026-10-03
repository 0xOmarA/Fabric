package import FabricJSON

/// A JSON object defined by the specification (ThirdPartyProtocol).
package struct ThirdPartyProtocol: JSONCodable, Equatable {
    /// Fields which may be used to identify a third-party user. These should be ordered to suggest the way
    /// that entities may be grouped, where higher groupings are ordered first. For example, the name of a
    /// network should be searched before the nickname of a user.
    package let userFields: [String]

    /// Fields which may be used to identify a third-party location. These should be ordered to suggest the
    /// way that entities may be grouped, where higher groupings are ordered first. For example, the name of a
    /// network should be searched before the name of a channel.
    package let locationFields: [String]

    /// A content URI representing an icon for the third-party protocol.
    package let icon: String?

    /// The type definitions for the fields defined in user_fields and location_fields. Each entry in those
    /// arrays MUST have an entry here. The string key for this object is the field name itself.
    package let fieldTypes: JSONMap<ThirdPartyProtocolFieldTypesValue>

    /// A list of objects representing independent instances of configuration. For example, multiple networks
    /// on IRC if multiple are provided by the same application service.
    package let instances: [ThirdPartyProtocolInstances]

    /// Members the specification does not define here, kept verbatim so re-encoding loses nothing.
    package let extensions: JSONObject

    /// Creates the value; optional members default to absent.
    package init(
        userFields: [String],
        locationFields: [String],
        icon: String? = nil,
        fieldTypes: JSONMap<ThirdPartyProtocolFieldTypesValue>,
        instances: [ThirdPartyProtocolInstances],
        extensions: JSONObject = JSONObject()
    ) {
        self.userFields = userFields
        self.locationFields = locationFields
        self.icon = icon
        self.fieldTypes = fieldTypes
        self.instances = instances
        self.extensions = extensions
    }

    /// Decodes the object, keeping unmodelled members in `extensions`.
    package init(json: JSONView) throws(JSONDecodingError) {
        userFields = try json.decode([String].self, at: "user_fields")
        locationFields = try json.decode([String].self, at: "location_fields")
        icon = try json.decodeOptional(String.self, at: "icon")
        fieldTypes = try json.decode(JSONMap<ThirdPartyProtocolFieldTypesValue>.self, at: "field_types")
        instances = try json.decode([ThirdPartyProtocolInstances].self, at: "instances")
        extensions = try json.unmodelledMembers(except: Self.modelledKeys)
    }

    /// Encodes the modelled members in specification order, then the extensions.
    package func jsonValue() -> JSONValue {
        JSONObject.assembled(
            [
                JSONObject.Member(key: "user_fields", value: userFields.jsonValue()),
                JSONObject.Member(key: "location_fields", value: locationFields.jsonValue()),
                icon.map { JSONObject.Member(key: "icon", value: $0.jsonValue()) },
                JSONObject.Member(key: "field_types", value: fieldTypes.jsonValue()),
                JSONObject.Member(key: "instances", value: instances.jsonValue()),
            ], extensions: extensions)
    }

    /// The keys this model reads; every other member lands in `extensions`.
    private static let modelledKeys: Set<JSONKey> = ["user_fields", "location_fields", "icon", "field_types", "instances"]
}
