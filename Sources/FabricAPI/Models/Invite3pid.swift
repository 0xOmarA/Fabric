package import FabricJSON

/// An element of the invite_3pid list of CreateRoomRequest.
package struct Invite3pid: JSONCodable, Equatable {
    /// The hostname+port of the identity server which should be used for third-party identifier lookups.
    package let idServer: String

    /// An access token previously registered with the identity server. Servers can treat this as optional to
    /// distinguish between r0.5-compatible clients and this specification version.
    package let idAccessToken: String

    /// The kind of address being passed in the address field, for example email (see the list of recognised
    /// values).
    package let medium: String

    /// The invitee's third-party identifier.
    package let address: String

    /// Members the specification does not define here, kept verbatim so re-encoding loses nothing.
    package let extensions: JSONObject

    /// Creates the value; optional members default to absent.
    package init(
        idServer: String,
        idAccessToken: String,
        medium: String,
        address: String,
        extensions: JSONObject = JSONObject()
    ) {
        self.idServer = idServer
        self.idAccessToken = idAccessToken
        self.medium = medium
        self.address = address
        self.extensions = extensions
    }

    /// Decodes the object, keeping unmodelled members in `extensions`.
    package init(json: JSONView) throws(JSONDecodingError) {
        idServer = try json.decode(String.self, at: "id_server")
        idAccessToken = try json.decode(String.self, at: "id_access_token")
        medium = try json.decode(String.self, at: "medium")
        address = try json.decode(String.self, at: "address")
        extensions = try json.unmodelledMembers(except: Self.modelledKeys)
    }

    /// Encodes the modelled members in specification order, then the extensions.
    package func jsonValue() -> JSONValue {
        JSONObject.assembled(
            [
                JSONObject.Member(key: "id_server", value: idServer.jsonValue()),
                JSONObject.Member(key: "id_access_token", value: idAccessToken.jsonValue()),
                JSONObject.Member(key: "medium", value: medium.jsonValue()),
                JSONObject.Member(key: "address", value: address.jsonValue()),
            ], extensions: extensions)
    }

    /// The keys this model reads; every other member lands in `extensions`.
    private static let modelledKeys: Set<JSONKey> = ["id_server", "id_access_token", "medium", "address"]
}
