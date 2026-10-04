package import FabricAPI
package import FabricJSON

/// `POST /keys/upload` with a body frozen by `e2ee.uploadKeys` (EI 1.13, backbone 4.5).
///
/// The generated `UploadKeys` endpoint re-encodes a typed request, which would decode and re-encode the stored
/// signed objects on every attempt. This endpoint is the same operation with the same metadata whose body is
/// the frozen JSON value exactly as committed, so every retry, by either process, sends identical bytes.
///
/// ```swift
/// let received = try await sender.send(FrozenKeysUpload(body: frozen.body), scope: device.scope, options: options)
/// ```
package struct FrozenKeysUpload: SpecEndpoint, Equatable {
    /// The generated response model: the one-time key counts per algorithm.
    package typealias Response = UploadKeysResponse
    /// `uploadKeys`.
    package static let operation = OperationID.uploadKeys
    /// `POST`.
    package static let method = HTTPMethod.post
    /// Needs the access token.
    package static let auth = AuthRequirement.accessToken
    /// Repeating it stores nothing twice: known key IDs are skipped (T1).
    package static let effect = EffectClass.idempotentWrite
    /// The key pool.
    package static let rateClass = RateClass.keys
    /// `/_matrix/client/v3`.
    package static let base = APIBase.clientV3
    /// The spec's path.
    package static let pathTemplate = "/keys/upload"

    /// The frozen body.
    package let frozenBody: JSONValue

    /// An upload of `body`.
    package init(body: JSONValue) {
        frozenBody = body
    }

    /// `/keys/upload`.
    package var path: EndpointPath {
        EndpointPath(base: Self.base, segments: [.literal("keys"), .literal("upload")])
    }

    /// No query items.
    package var query: [QueryItem] { [] }

    /// The frozen body's compact bytes.
    package var body: RequestBody { .json(EncodedJSON(frozenBody)) }

    /// The standard deadlines.
    package var timeout: TimeoutProfile { .standard }

    /// Decodes the counts.
    package static func decode(_ response: HTTPResponse) throws(ResponseDecodingError) -> UploadKeysResponse {
        try ResponseDecoding.decode(UploadKeysResponse.self, from: response)
    }
}
