package import FabricJSON

/// The key data
package struct KeyBackupData: JSONCodable, Equatable {
    /// The index of the first message in the session that the key can decrypt.
    package let firstMessageIndex: Int64

    /// The number of times this key has been forwarded via key-sharing between devices.
    package let forwardedCount: Int64

    /// Whether the device backing up the key verified the device that the key is from.
    package let isVerified: Bool

    /// Algorithm-dependent data. See the documentation for the backup algorithms in Server-side key backups
    /// for more information on the expected format of the data.
    package let sessionData: JSONObject

    /// Members the specification does not define here, kept verbatim so re-encoding loses nothing.
    package let extensions: JSONObject

    /// Creates the value; optional members default to absent.
    package init(
        firstMessageIndex: Int64,
        forwardedCount: Int64,
        isVerified: Bool,
        sessionData: JSONObject,
        extensions: JSONObject = JSONObject()
    ) {
        self.firstMessageIndex = firstMessageIndex
        self.forwardedCount = forwardedCount
        self.isVerified = isVerified
        self.sessionData = sessionData
        self.extensions = extensions
    }

    /// Decodes the object, keeping unmodelled members in `extensions`.
    package init(json: JSONView) throws(JSONDecodingError) {
        firstMessageIndex = try json.decode(Int64.self, at: "first_message_index")
        forwardedCount = try json.decode(Int64.self, at: "forwarded_count")
        isVerified = try json.decode(Bool.self, at: "is_verified")
        sessionData = try json.decode(JSONObject.self, at: "session_data")
        extensions = try json.unmodelledMembers(except: Self.modelledKeys)
    }

    /// Encodes the modelled members in specification order, then the extensions.
    package func jsonValue() -> JSONValue {
        JSONObject.assembled(
            [
                JSONObject.Member(key: "first_message_index", value: firstMessageIndex.jsonValue()),
                JSONObject.Member(key: "forwarded_count", value: forwardedCount.jsonValue()),
                JSONObject.Member(key: "is_verified", value: isVerified.jsonValue()),
                JSONObject.Member(key: "session_data", value: sessionData.jsonValue()),
            ], extensions: extensions)
    }

    /// The keys this model reads; every other member lands in `extensions`.
    private static let modelledKeys: Set<JSONKey> = ["first_message_index", "forwarded_count", "is_verified", "session_data"]
}
