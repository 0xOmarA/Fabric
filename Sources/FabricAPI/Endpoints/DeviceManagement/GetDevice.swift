package import FabricCore

/// Get a single device
///
/// `GET /_matrix/client/v3/devices/{deviceId}`
package struct GetDevice: SpecEndpoint, ReadEndpoint, Equatable {
    /// The decoded success response.
    package typealias Response = ClientDevice
    /// The operation.
    package static let operation = OperationID.getDevice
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
    package static let pathTemplate = "/devices/{deviceId}"

    /// The device to retrieve.
    package let deviceId: DeviceId

    /// Creates the request; a missing required parameter does not compile.
    package init(
        deviceId: DeviceId
    ) {
        self.deviceId = deviceId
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
