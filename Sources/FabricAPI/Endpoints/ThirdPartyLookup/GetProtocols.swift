package import FabricJSON

/// Retrieve metadata about all protocols that a homeserver supports.
///
/// `GET /_matrix/client/v3/thirdparty/protocols`
package struct GetProtocols: SpecEndpoint, ReadEndpoint, Equatable {
    /// The decoded success response.
    package typealias Response = JSONMap<ThirdPartyProtocol>
    /// The operation.
    package static let operation = OperationID.getProtocols
    /// The HTTP method.
    package static let method = HTTPMethod.get
    /// How the operation authenticates.
    package static let auth = AuthRequirement.accessToken
    /// What repeating the request does on the server.
    package static let effect = EffectClass.read
    /// The coordinator pool the request belongs to.
    package static let rateClass = RateClass.fetch
    /// The prefix family of the path.
    package static let base = APIBase.clientV3
    /// The path template as the specification spells it, relative to the family prefix.
    package static let pathTemplate = "/thirdparty/protocols"

    /// Creates the request; a missing required parameter does not compile.
    package init() {}

    /// The path built from the stored parameters, with parameters percent-encoded when rendered.
    package var path: EndpointPath {
        EndpointPath(base: Self.base, segments: [.literal("thirdparty"), .literal("protocols")])
    }

    /// The query items, formatted without a locale.
    package var query: [QueryItem] {
        []
    }

    /// The request body.
    package var body: RequestBody {
        .none
    }

    /// The first-byte and idle deadlines of the request.
    package var timeout: TimeoutProfile {
        .standard
    }

    /// Decodes the success response.
    package static func decode(_ response: HTTPResponse) throws(ResponseDecodingError) -> Response {
        try ResponseDecoding.decode(Response.self, from: response)
    }
}

/// Definition of valid values for a field.
package struct ThirdPartyProtocolFieldTypesValue: JSONCodable, Equatable {
    /// A regular expression for validation of a field's value. This may be relatively coarse to verify the
    /// value as the application service providing this protocol may apply additional validation or filtering.
    package let regexp: String

    /// A placeholder serving as a valid example of the field value.
    package let placeholder: String

    /// Members the specification does not define here, kept verbatim so re-encoding loses nothing.
    package let extensions: JSONObject

    /// Creates the value; optional members default to absent.
    package init(
        regexp: String,
        placeholder: String,
        extensions: JSONObject = JSONObject()
    ) {
        self.regexp = regexp
        self.placeholder = placeholder
        self.extensions = extensions
    }

    /// Decodes the object, keeping unmodelled members in `extensions`.
    package init(json: JSONView) throws(JSONDecodingError) {
        regexp = try json.decode(String.self, at: "regexp")
        placeholder = try json.decode(String.self, at: "placeholder")
        extensions = try json.unmodelledMembers(except: Self.modelledKeys)
    }

    /// Encodes the modelled members in specification order, then the extensions.
    package func jsonValue() -> JSONValue {
        JSONObject.assembled(
            [
                JSONObject.Member(key: "regexp", value: regexp.jsonValue()),
                JSONObject.Member(key: "placeholder", value: placeholder.jsonValue()),
            ], extensions: extensions)
    }

    /// The keys this model reads; every other member lands in `extensions`.
    private static let modelledKeys: Set<JSONKey> = ["regexp", "placeholder"]
}

/// A JSON object defined by the specification (ThirdPartyProtocolInstances).
package struct ThirdPartyProtocolInstances: JSONCodable, Equatable {
    /// A human-readable description for the protocol, such as the name.
    package let desc: String

    /// An optional content URI representing the protocol. Overrides the one provided at the higher level
    /// Protocol object.
    package let icon: String?

    /// Preset values for fields the client may use to search by.
    package let fields: JSONObject

    /// A unique identifier across all instances.
    package let networkId: String

    /// A unique identifier for this instance on the homeserver. This field is added to the response of GET
    /// /_matrix/app/v1/thirdparty/protocol/{protocol} by the homeserver.
    package let instanceId: String?

    /// Members the specification does not define here, kept verbatim so re-encoding loses nothing.
    package let extensions: JSONObject

    /// Creates the value; optional members default to absent.
    package init(
        desc: String,
        icon: String? = nil,
        fields: JSONObject,
        networkId: String,
        instanceId: String? = nil,
        extensions: JSONObject = JSONObject()
    ) {
        self.desc = desc
        self.icon = icon
        self.fields = fields
        self.networkId = networkId
        self.instanceId = instanceId
        self.extensions = extensions
    }

    /// Decodes the object, keeping unmodelled members in `extensions`.
    package init(json: JSONView) throws(JSONDecodingError) {
        desc = try json.decode(String.self, at: "desc")
        icon = try json.decodeOptional(String.self, at: "icon")
        fields = try json.decode(JSONObject.self, at: "fields")
        networkId = try json.decode(String.self, at: "network_id")
        instanceId = try json.decodeOptional(String.self, at: "instance_id")
        extensions = try json.unmodelledMembers(except: Self.modelledKeys)
    }

    /// Encodes the modelled members in specification order, then the extensions.
    package func jsonValue() -> JSONValue {
        JSONObject.assembled(
            [
                JSONObject.Member(key: "desc", value: desc.jsonValue()),
                icon.map { JSONObject.Member(key: "icon", value: $0.jsonValue()) },
                JSONObject.Member(key: "fields", value: fields.jsonValue()),
                JSONObject.Member(key: "network_id", value: networkId.jsonValue()),
                instanceId.map { JSONObject.Member(key: "instance_id", value: $0.jsonValue()) },
            ], extensions: extensions)
    }

    /// The keys this model reads; every other member lands in `extensions`.
    private static let modelledKeys: Set<JSONKey> = ["desc", "icon", "fields", "network_id", "instance_id"]
}
