package import FabricCore
package import FabricJSON

/// Create or update a device
///
/// `PUT /_matrix/client/v3/devices/{deviceId}`
package struct UpdateDevice: SpecEndpoint, Equatable {
    /// The decoded success response.
    package typealias Response = JSONObject
    /// The operation.
    package static let operation = OperationID.updateDevice
    /// The HTTP method.
    package static let method = HTTPMethod.put
    /// How the operation authenticates.
    package static let auth = AuthRequirement.accessToken
    /// What repeating the request does on the server.
    package static let effect = EffectClass.idempotentWrite
    /// The coordinator pool the request belongs to.
    package static let rateClass = RateClass.send
    /// The prefix family of the path.
    package static let base = APIBase.clientV3
    /// The path template as the specification spells it, relative to the family prefix.
    package static let pathTemplate = "/devices/{deviceId}"

    /// The device to update.
    package let deviceId: DeviceId

    /// The JSON request body.
    package let request: UpdateDeviceRequest

    /// Creates the request; a missing required parameter does not compile.
    package init(
        deviceId: DeviceId,
        request: UpdateDeviceRequest = UpdateDeviceRequest()
    ) {
        self.deviceId = deviceId
        self.request = request
    }

    /// The path built from the stored parameters, with parameters percent-encoded when rendered.
    package var path: EndpointPath {
        EndpointPath(base: Self.base, segments: [.literal("devices"), .parameter(deviceId.rawValue)])
    }

    /// The query items, formatted without a locale.
    package var query: [QueryItem] {
        []
    }

    /// The request body.
    package var body: RequestBody {
        .json(EncodedJSON(request.jsonValue()))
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

/// A JSON object defined by the specification (UpdateDeviceRequest).
package struct UpdateDeviceRequest: JSONCodable, Equatable {
    /// The new display name for this device. If not given, the display name is unchanged.
    package let displayName: String?

    /// Members the specification does not define here, kept verbatim so re-encoding loses nothing.
    package let extensions: JSONObject

    /// Creates the value; optional members default to absent.
    package init(
        displayName: String? = nil,
        extensions: JSONObject = JSONObject()
    ) {
        self.displayName = displayName
        self.extensions = extensions
    }

    /// Decodes the object, keeping unmodelled members in `extensions`.
    package init(json: JSONView) throws(JSONDecodingError) {
        displayName = try json.decodeOptional(String.self, at: "display_name")
        extensions = try json.unmodelledMembers(except: Self.modelledKeys)
    }

    /// Encodes the modelled members in specification order, then the extensions.
    package func jsonValue() -> JSONValue {
        JSONObject.assembled(
            [
                displayName.map { JSONObject.Member(key: "display_name", value: $0.jsonValue()) },
            ], extensions: extensions)
    }

    /// The keys this model reads; every other member lands in `extensions`.
    private static let modelledKeys: Set<JSONKey> = ["display_name"]
}
