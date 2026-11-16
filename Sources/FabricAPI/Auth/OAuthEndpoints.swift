/// Dynamic client registration at the authorisation server (RFC 7591). Not a Client-Server operation: it
/// goes to the absolute URL of the persisted authorisation-server metadata.
package struct OAuthRegister: Endpoint, Equatable {
    /// The registered client.
    package typealias Response = OAuthClientRegistration
    /// The operation.
    package static let operation = OperationID.oauthRegister
    /// The HTTP method.
    package static let method = HTTPMethod.post
    /// No token: the client does not exist yet.
    package static let auth = AuthRequirement.none
    /// Registering twice makes two clients.
    package static let effect = EffectClass.nonIdempotentWrite
    /// The coordinator pool.
    package static let rateClass = RateClass.authentication

    /// The `registration_endpoint` of the metadata.
    package let endpoint: EndpointURL
    /// The client metadata to register.
    package let metadata: OAuthClientMetadata

    /// Registers `metadata` at `endpoint`.
    package init(endpoint: EndpointURL, metadata: OAuthClientMetadata) {
        self.endpoint = endpoint
        self.metadata = metadata
    }

    /// The absolute address.
    package var location: EndpointLocation { .absolute(endpoint) }

    /// No query.
    package var query: [QueryItem] { [] }

    /// The metadata as JSON.
    package var body: RequestBody { .json(EncodedJSON(metadata.jsonValue())) }

    /// Standard deadlines.
    package var timeout: TimeoutProfile { .standard }

    /// Decodes the registration.
    package static func decode(_ response: HTTPResponse) throws(ResponseDecodingError) -> Response {
        try ResponseDecoding.decode(Response.self, from: response)
    }
}

/// The token endpoint: code exchange, refresh and device grants.
package struct OAuthToken: Endpoint, Equatable {
    /// The tokens.
    package typealias Response = OAuthTokenResponse
    /// The operation.
    package static let operation = OperationID.oauthToken
    /// The HTTP method.
    package static let method = HTTPMethod.post
    /// The grant authenticates the request.
    package static let auth = AuthRequirement.none
    /// A refresh token is consumed by use.
    package static let effect = EffectClass.nonIdempotentWrite
    /// The coordinator pool.
    package static let rateClass = RateClass.authentication

    /// The `token_endpoint` of the metadata.
    package let endpoint: EndpointURL
    /// The grant.
    package let request: OAuthTokenRequest

    /// Exercises `request` at `endpoint`.
    package init(endpoint: EndpointURL, request: OAuthTokenRequest) {
        self.endpoint = endpoint
        self.request = request
    }

    /// The absolute address.
    package var location: EndpointLocation { .absolute(endpoint) }

    /// No query.
    package var query: [QueryItem] { [] }

    /// The grant as a form.
    package var body: RequestBody { .form(request.form) }

    /// A token answer's deadlines: its grant is spent once the server answered (`TimeoutProfile.tokenRotation`).
    package var timeout: TimeoutProfile { .tokenRotation }

    /// Decodes the tokens.
    package static func decode(_ response: HTTPResponse) throws(ResponseDecodingError) -> Response {
        try ResponseDecoding.decode(Response.self, from: response)
    }
}

/// The revocation endpoint: invalidates an access or refresh token.
package struct OAuthRevoke: Endpoint, Equatable {
    /// Revocation answers with an empty body.
    package typealias Response = EmptyResponse
    /// The operation.
    package static let operation = OperationID.oauthRevoke
    /// The HTTP method.
    package static let method = HTTPMethod.post
    /// The token authenticates the request.
    package static let auth = AuthRequirement.none
    /// Revoking a revoked token has the same effect.
    package static let effect = EffectClass.idempotentWrite
    /// The coordinator pool.
    package static let rateClass = RateClass.authentication

    /// The `revocation_endpoint` of the metadata.
    package let endpoint: EndpointURL
    /// The token to revoke.
    package let request: OAuthRevocationRequest

    /// Revokes the token of `request` at `endpoint`.
    package init(endpoint: EndpointURL, request: OAuthRevocationRequest) {
        self.endpoint = endpoint
        self.request = request
    }

    /// The absolute address.
    package var location: EndpointLocation { .absolute(endpoint) }

    /// No query.
    package var query: [QueryItem] { [] }

    /// The token as a form.
    package var body: RequestBody { .form(request.form) }

    /// Standard deadlines.
    package var timeout: TimeoutProfile { .standard }

    /// The body is not read.
    package static func decode(_ response: HTTPResponse) throws(ResponseDecodingError) -> Response {
        EmptyResponse()
    }
}

/// The device authorisation endpoint (RFC 8628).
package struct OAuthDeviceAuthorization: Endpoint, Equatable {
    /// The device code and what to show the user.
    package typealias Response = DeviceAuthorizationResponse
    /// The operation.
    package static let operation = OperationID.oauthDeviceAuthorization
    /// The HTTP method.
    package static let method = HTTPMethod.post
    /// The client ID authenticates the request.
    package static let auth = AuthRequirement.none
    /// Every call starts a new authorisation.
    package static let effect = EffectClass.nonIdempotentWrite
    /// The coordinator pool.
    package static let rateClass = RateClass.authentication

    /// The `device_authorization_endpoint` of the metadata.
    package let endpoint: EndpointURL
    /// The client and scope.
    package let request: DeviceAuthorizationRequest

    /// Starts a device authorisation with `request` at `endpoint`.
    package init(endpoint: EndpointURL, request: DeviceAuthorizationRequest) {
        self.endpoint = endpoint
        self.request = request
    }

    /// The absolute address.
    package var location: EndpointLocation { .absolute(endpoint) }

    /// No query.
    package var query: [QueryItem] { [] }

    /// The request as a form.
    package var body: RequestBody { .form(request.form) }

    /// Discovery-style deadlines: the user is waiting and can cancel.
    package var timeout: TimeoutProfile { .discovery }

    /// Decodes the answer.
    package static func decode(_ response: HTTPResponse) throws(ResponseDecodingError) -> Response {
        try ResponseDecoding.decode(Response.self, from: response)
    }
}
