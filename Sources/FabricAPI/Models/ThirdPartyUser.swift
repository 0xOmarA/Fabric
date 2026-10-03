package import FabricJSON

/// A JSON object defined by the specification (ThirdPartyUser).
package struct ThirdPartyUser: JSONCodable, Equatable {
    /// A Matrix User ID representing a third-party user.
    package let userid: String

    /// The protocol ID that the third-party location is a part of.
    package let `protocol`: String

    /// Information used to identify this third-party location.
    package let fields: JSONObject

    /// Members the specification does not define here, kept verbatim so re-encoding loses nothing.
    package let extensions: JSONObject

    /// Creates the value; optional members default to absent.
    package init(
        userid: String,
        `protocol`: String,
        fields: JSONObject,
        extensions: JSONObject = JSONObject()
    ) {
        self.userid = userid
        self.`protocol` = `protocol`
        self.fields = fields
        self.extensions = extensions
    }

    /// Decodes the object, keeping unmodelled members in `extensions`.
    package init(json: JSONView) throws(JSONDecodingError) {
        userid = try json.decode(String.self, at: "userid")
        `protocol` = try json.decode(String.self, at: "protocol")
        fields = try json.decode(JSONObject.self, at: "fields")
        extensions = try json.unmodelledMembers(except: Self.modelledKeys)
    }

    /// Encodes the modelled members in specification order, then the extensions.
    package func jsonValue() -> JSONValue {
        JSONObject.assembled(
            [
                JSONObject.Member(key: "userid", value: userid.jsonValue()),
                JSONObject.Member(key: "protocol", value: `protocol`.jsonValue()),
                JSONObject.Member(key: "fields", value: fields.jsonValue()),
            ], extensions: extensions)
    }

    /// The keys this model reads; every other member lands in `extensions`.
    private static let modelledKeys: Set<JSONKey> = ["userid", "protocol", "fields"]
}
