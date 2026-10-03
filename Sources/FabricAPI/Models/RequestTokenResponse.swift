package import FabricJSON

/// A JSON object defined by the specification (RequestTokenResponse).
package struct RequestTokenResponse: JSONCodable, Equatable {
    /// The session ID. Session IDs are opaque strings that must consist entirely of the characters
    /// [0-9a-zA-Z.=_-]. Their length must not exceed 255 characters and they must not be empty.
    package let sid: String

    /// An optional field containing a URL where the client must submit the validation token, with identical
    /// request and response parameters and error codes to the Identity Service API's POST
    /// /validate/email/submitToken and POST /validate/msisdn/submitToken endpoints (without the requirement
    /// for an access token).
    package let submitUrl: String?

    /// Members the specification does not define here, kept verbatim so re-encoding loses nothing.
    package let extensions: JSONObject

    /// Creates the value; optional members default to absent.
    package init(
        sid: String,
        submitUrl: String? = nil,
        extensions: JSONObject = JSONObject()
    ) {
        self.sid = sid
        self.submitUrl = submitUrl
        self.extensions = extensions
    }

    /// Decodes the object, keeping unmodelled members in `extensions`.
    package init(json: JSONView) throws(JSONDecodingError) {
        sid = try json.decode(String.self, at: "sid")
        submitUrl = try json.decodeOptional(String.self, at: "submit_url")
        extensions = try json.unmodelledMembers(except: Self.modelledKeys)
    }

    /// Encodes the modelled members in specification order, then the extensions.
    package func jsonValue() -> JSONValue {
        JSONObject.assembled(
            [
                JSONObject.Member(key: "sid", value: sid.jsonValue()),
                submitUrl.map { JSONObject.Member(key: "submit_url", value: $0.jsonValue()) },
            ], extensions: extensions)
    }

    /// The keys this model reads; every other member lands in `extensions`.
    private static let modelledKeys: Set<JSONKey> = ["sid", "submit_url"]
}
