package import FabricJSON

/// Used by clients to discover identity server information.
package struct WellKnownIdentityServer: JSONCodable, Equatable {
    /// The base URL for the identity server for client-server connections.
    package let baseUrl: String

    /// Members the specification does not define here, kept verbatim so re-encoding loses nothing.
    package let extensions: JSONObject

    /// Creates the value; optional members default to absent.
    package init(
        baseUrl: String,
        extensions: JSONObject = JSONObject()
    ) {
        self.baseUrl = baseUrl
        self.extensions = extensions
    }

    /// Decodes the object, keeping unmodelled members in `extensions`.
    package init(json: JSONView) throws(JSONDecodingError) {
        baseUrl = try json.decode(String.self, at: "base_url")
        extensions = try json.unmodelledMembers(except: Self.modelledKeys)
    }

    /// Encodes the modelled members in specification order, then the extensions.
    package func jsonValue() -> JSONValue {
        JSONObject.assembled(
            [
                JSONObject.Member(key: "base_url", value: baseUrl.jsonValue()),
            ], extensions: extensions)
    }

    /// The keys this model reads; every other member lands in `extensions`.
    private static let modelledKeys: Set<JSONKey> = ["base_url"]
}
