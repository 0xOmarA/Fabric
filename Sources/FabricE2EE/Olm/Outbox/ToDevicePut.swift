package import FabricAPI
internal import FabricCore
package import FabricJSON

/// `PUT /sendToDevice/{eventType}/{txnId}` with a body frozen by `e2ee.sendToDevice` or `e2ee.repairChannel`
/// (EI 1.15, backbone 4.5).
///
/// The generated `SendToDevice` endpoint re-encodes a typed request; this one sends the committed JSON value
/// with its committed transaction ID, so every retry by either process repeats the same bytes and the server
/// deduplicates by the ID.
///
/// ```swift
/// _ = try await sender.send(ToDevicePut(frozen), scope: device.scope, options: options)
/// ```
package struct ToDevicePut: SpecEndpoint, Equatable {
    /// The empty response object.
    package typealias Response = JSONObject
    /// `sendToDevice`.
    package static let operation = OperationID.sendToDevice
    /// `PUT`.
    package static let method = HTTPMethod.put
    /// Needs the access token.
    package static let auth = AuthRequirement.accessToken
    /// Deduplicated by transaction ID.
    package static let effect = EffectClass.idempotentWrite
    /// The key pool.
    package static let rateClass = RateClass.keys
    /// `/_matrix/client/v3`.
    package static let base = APIBase.clientV3
    /// The spec's path.
    package static let pathTemplate = "/sendToDevice/{eventType}/{txnId}"

    /// The frozen request.
    package let frozen: FrozenToDevice

    /// The request of `frozen`.
    package init(_ frozen: FrozenToDevice) {
        self.frozen = frozen
    }

    /// `/sendToDevice/{eventType}/{txnId}`.
    package var path: EndpointPath {
        EndpointPath(
            base: Self.base,
            segments: [.literal("sendToDevice"), .parameter(frozen.eventType.rawValue), .parameter(frozen.transaction.rawValue)])
    }

    /// No query items.
    package var query: [QueryItem] { [] }

    /// The frozen body's compact bytes.
    package var body: RequestBody { .json(EncodedJSON(frozen.body)) }

    /// The standard deadlines.
    package var timeout: TimeoutProfile { .standard }

    /// Decodes the empty object.
    package static func decode(_ response: HTTPResponse) throws(ResponseDecodingError) -> JSONObject {
        try ResponseDecoding.decode(JSONObject.self, from: response)
    }
}
