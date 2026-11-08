package import FabricJSON

/// The validation token of a third-party session, posted to the `submit_url` a `requestToken` answer named
/// (`RequestTokenResponse.submitUrl`). Not a Client-Server path: the address is absolute and takes the body of the
/// Identity Service API's `POST /validate/msisdn/submitToken` (and `/validate/email/submitToken`), without an
/// access token.
///
/// ```swift
/// let endpoint = SubmitValidationToken(
///     endpoint: url, request: ValidationTokenRequest(sid: sid, clientSecret: secret, token: code))
/// let accepted = try await sender.send(endpoint, scope: .anonymous(homeserver), options: options).value.success
/// ```
package struct SubmitValidationToken: Endpoint, Equatable {
    /// Whether the token validated the session.
    package typealias Response = ValidationTokenResponse
    /// The operation.
    package static let operation = OperationID.submitValidationToken
    /// The HTTP method.
    package static let method = HTTPMethod.post
    /// The session ID and client secret identify the request; the spec takes no access token there.
    package static let auth = AuthRequirement.none
    /// Submitting the same token again validates the same session again.
    package static let effect = EffectClass.idempotentWrite
    /// The coordinator pool of the sign-in and registration requests it belongs to.
    package static let rateClass = RateClass.authentication

    /// The `submit_url` of the token request.
    package let endpoint: EndpointURL
    /// The session, its secret and the token the user received.
    package let request: ValidationTokenRequest

    /// Submits `request` at `endpoint`.
    package init(endpoint: EndpointURL, request: ValidationTokenRequest) {
        self.endpoint = endpoint
        self.request = request
    }

    /// The absolute address.
    package var location: EndpointLocation { .absolute(endpoint) }

    /// No query.
    package var query: [QueryItem] { [] }

    /// The session, secret and token as JSON.
    package var body: RequestBody { .json(EncodedJSON(request.jsonValue())) }

    /// Standard deadlines.
    package var timeout: TimeoutProfile { .standard }

    /// Decodes the verdict.
    package static func decode(_ response: HTTPResponse) throws(ResponseDecodingError) -> Response {
        try ResponseDecoding.decode(Response.self, from: response)
    }
}

/// The body of a token submission: `{sid, client_secret, token}`.
package struct ValidationTokenRequest: JSONCodable, Sendable, Hashable {
    /// The session ID the token request returned.
    package let sid: String
    /// The client secret the token request was sent with.
    package let clientSecret: String
    /// The token the user received, passed on exactly as typed (the server may compare it case-insensitively).
    package let token: String

    /// A submission of `token` for the session `sid` opened with `clientSecret`.
    package init(sid: String, clientSecret: String, token: String) {
        self.sid = sid
        self.clientSecret = clientSecret
        self.token = token
    }

    /// Decodes the object.
    package init(json: JSONView) throws(JSONDecodingError) {
        sid = try json.decode(String.self, at: "sid")
        clientSecret = try json.decode(String.self, at: "client_secret")
        token = try json.decode(String.self, at: "token")
    }

    /// Encodes the object in the spec's member order.
    package func jsonValue() -> JSONValue {
        JSONObject.assembled(
            [
                JSONObject.Member(key: "sid", value: .string(sid)),
                JSONObject.Member(key: "client_secret", value: .string(clientSecret)),
                JSONObject.Member(key: "token", value: .string(token)),
            ], extensions: JSONObject())
    }
}

/// The answer of a token submission: `{"success": Bool}`. Servers before v1.18 answer a wrong token with
/// `success: false`; later ones with `M_TOKEN_INCORRECT`.
package struct ValidationTokenResponse: JSONCodable, Sendable, Hashable {
    /// Whether the token validated the session.
    package let success: Bool

    /// A verdict.
    package init(success: Bool) {
        self.success = success
    }

    /// Decodes the object.
    package init(json: JSONView) throws(JSONDecodingError) {
        success = try json.decode(Bool.self, at: "success")
    }

    /// Encodes the object.
    package func jsonValue() -> JSONValue {
        ["success": .bool(success)]
    }
}
