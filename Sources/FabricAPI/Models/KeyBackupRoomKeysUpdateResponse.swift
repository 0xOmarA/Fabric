package import FabricJSON

/// A JSON object defined by the specification (KeyBackupRoomKeysUpdateResponse).
package struct KeyBackupRoomKeysUpdateResponse: JSONCodable, Equatable {
    /// The new etag value representing stored keys in the backup.
    package let etag: String

    /// The number of keys stored in the backup
    package let count: Int64

    /// Members the specification does not define here, kept verbatim so re-encoding loses nothing.
    package let extensions: JSONObject

    /// Creates the value; optional members default to absent.
    package init(
        etag: String,
        count: Int64,
        extensions: JSONObject = JSONObject()
    ) {
        self.etag = etag
        self.count = count
        self.extensions = extensions
    }

    /// Decodes the object, keeping unmodelled members in `extensions`.
    package init(json: JSONView) throws(JSONDecodingError) {
        etag = try json.decode(String.self, at: "etag")
        count = try json.decode(Int64.self, at: "count")
        extensions = try json.unmodelledMembers(except: Self.modelledKeys)
    }

    /// Encodes the modelled members in specification order, then the extensions.
    package func jsonValue() -> JSONValue {
        JSONObject.assembled(
            [
                JSONObject.Member(key: "etag", value: etag.jsonValue()),
                JSONObject.Member(key: "count", value: count.jsonValue()),
            ], extensions: extensions)
    }

    /// The keys this model reads; every other member lands in `extensions`.
    private static let modelledKeys: Set<JSONKey> = ["etag", "count"]
}
