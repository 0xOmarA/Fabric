package import FabricJSON

/// The backed up keys for a room.
package struct RoomKeyBackup: JSONCodable, Equatable {
    /// A map of session IDs to key data.
    package let sessions: JSONMap<KeyBackupData>

    /// Members the specification does not define here, kept verbatim so re-encoding loses nothing.
    package let extensions: JSONObject

    /// Creates the value; optional members default to absent.
    package init(
        sessions: JSONMap<KeyBackupData>,
        extensions: JSONObject = JSONObject()
    ) {
        self.sessions = sessions
        self.extensions = extensions
    }

    /// Decodes the object, keeping unmodelled members in `extensions`.
    package init(json: JSONView) throws(JSONDecodingError) {
        sessions = try json.decode(JSONMap<KeyBackupData>.self, at: "sessions")
        extensions = try json.unmodelledMembers(except: Self.modelledKeys)
    }

    /// Encodes the modelled members in specification order, then the extensions.
    package func jsonValue() -> JSONValue {
        JSONObject.assembled(
            [
                JSONObject.Member(key: "sessions", value: sessions.jsonValue()),
            ], extensions: extensions)
    }

    /// The keys this model reads; every other member lands in `extensions`.
    private static let modelledKeys: Set<JSONKey> = ["sessions"]
}
