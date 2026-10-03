package import FabricJSON

/// The content of an `m.room.third_party_invite` state event (spec `third_party_invites.md`).
///
/// A consumed or revoked invite has an empty content, which fails the required members and so reads as
/// "no invite" in the state map.
package struct ThirdPartyInviteContent: JSONCodable, Sendable, Hashable {
    /// A user-readable name for the invitee.
    package var displayName: String
    /// The URL to check that the public key is still valid.
    package var keyValidityUrl: String
    /// The identity server's public key as unpadded Base64.
    package var publicKey: String
    /// Further public keys of the identity server.
    package var publicKeys: [ThirdPartyPublicKey]?
    /// Members this type does not model, kept verbatim.
    package var extensions: JSONObject

    /// A third-party invite.
    package init(
        displayName: String, keyValidityUrl: String, publicKey: String,
        publicKeys: [ThirdPartyPublicKey]? = nil, extensions: JSONObject = JSONObject()
    ) {
        self.displayName = displayName
        self.keyValidityUrl = keyValidityUrl
        self.publicKey = publicKey
        self.publicKeys = publicKeys
        self.extensions = extensions
    }

    /// Decodes a third-party invite; the first three members are required.
    package init(json: JSONView) throws(JSONDecodingError) {
        var fields = try ContentFields(json)
        displayName = try fields.required("display_name", as: String.self)
        keyValidityUrl = try fields.required("key_validity_url", as: String.self)
        publicKey = try fields.required("public_key", as: String.self)
        publicKeys = fields.lenient("public_keys", as: [ThirdPartyPublicKey].self)
        extensions = try fields.extensions()
    }

    /// Encodes the third-party invite.
    package func jsonValue() -> JSONValue {
        var writer = ContentWriter()
        writer.write("display_name", displayName)
        writer.write("key_validity_url", keyValidityUrl)
        writer.write("public_key", publicKey)
        writer.writeIfPresent("public_keys", publicKeys)
        return writer.finish(extensions: extensions)
    }
}

/// One public key of an identity server in a third-party invite.
package struct ThirdPartyPublicKey: JSONCodable, Sendable, Hashable {
    /// The URL to check that the key is still valid.
    package var keyValidityUrl: String?
    /// The key as unpadded Base64.
    package var publicKey: String
    /// Members this type does not model, kept verbatim.
    package var extensions: JSONObject

    /// A public key.
    package init(keyValidityUrl: String? = nil, publicKey: String, extensions: JSONObject = JSONObject()) {
        self.keyValidityUrl = keyValidityUrl
        self.publicKey = publicKey
        self.extensions = extensions
    }

    /// Decodes a public key; `public_key` is required.
    package init(json: JSONView) throws(JSONDecodingError) {
        var fields = try ContentFields(json)
        keyValidityUrl = fields.lenient("key_validity_url", as: String.self)
        publicKey = try fields.required("public_key", as: String.self)
        extensions = try fields.extensions()
    }

    /// Encodes the public key.
    package func jsonValue() -> JSONValue {
        var writer = ContentWriter()
        writer.writeIfPresent("key_validity_url", keyValidityUrl)
        writer.write("public_key", publicKey)
        return writer.finish(extensions: extensions)
    }
}
