package import FabricCore
package import FabricJSON

/// A JSON object defined by the specification (OpenIdTokenResponse).
package struct OpenIdTokenResponse: JSONCodable, Equatable {
    /// An access token the consumer may use to verify the identity of the person who generated the token.
    /// This is given to the federation API GET /openid/userinfo to verify the user's identity.
    package let accessToken: AccessToken

    /// The string Bearer.
    package let tokenType: String

    /// The homeserver domain the consumer should use when attempting to verify the user's identity.
    package let matrixServerName: String

    /// The number of seconds before this token expires and a new one must be generated.
    package let expiresIn: Int64

    /// Members the specification does not define here, kept verbatim so re-encoding loses nothing.
    package let extensions: JSONObject

    /// Creates the value; optional members default to absent.
    package init(
        accessToken: AccessToken,
        tokenType: String,
        matrixServerName: String,
        expiresIn: Int64,
        extensions: JSONObject = JSONObject()
    ) {
        self.accessToken = accessToken
        self.tokenType = tokenType
        self.matrixServerName = matrixServerName
        self.expiresIn = expiresIn
        self.extensions = extensions
    }

    /// Decodes the object, keeping unmodelled members in `extensions`.
    package init(json: JSONView) throws(JSONDecodingError) {
        accessToken = try json.decode(AccessToken.self, at: "access_token")
        tokenType = try json.decode(String.self, at: "token_type")
        matrixServerName = try json.decode(String.self, at: "matrix_server_name")
        expiresIn = try json.decode(Int64.self, at: "expires_in")
        extensions = try json.unmodelledMembers(except: Self.modelledKeys)
    }

    /// Encodes the modelled members in specification order, then the extensions.
    package func jsonValue() -> JSONValue {
        JSONObject.assembled(
            [
                JSONObject.Member(key: "access_token", value: accessToken.jsonValue()),
                JSONObject.Member(key: "token_type", value: tokenType.jsonValue()),
                JSONObject.Member(key: "matrix_server_name", value: matrixServerName.jsonValue()),
                JSONObject.Member(key: "expires_in", value: expiresIn.jsonValue()),
            ], extensions: extensions)
    }

    /// The keys this model reads; every other member lands in `extensions`.
    private static let modelledKeys: Set<JSONKey> = ["access_token", "token_type", "matrix_server_name", "expires_in"]
}
