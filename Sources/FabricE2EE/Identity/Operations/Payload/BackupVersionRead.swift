internal import FabricCore
package import FabricAPI
package import FabricJSON

/// `GET /room_keys/version` as an operation keeps it.
package enum VersionRead: Sendable, Equatable, JSONCodable {
    /// The server has no backup (404 `M_NOT_FOUND`).
    case none
    /// The current version.
    case version(ServerBackupVersion)

    /// Decodes `null` or the version.
    package init(json: JSONView) throws(JSONDecodingError) {
        self = json.isNull ? .none : .version(try ServerBackupVersion(json: json))
    }

    /// Encodes `null` or the version.
    package func jsonValue() -> JSONValue {
        switch self {
        case .none: .null
        case .version(let version): version.jsonValue()
        }
    }
}

/// One backup version as the server returned it.
package struct ServerBackupVersion: Sendable, Equatable, JSONCodable {
    /// The version.
    let version: BackupVersionID
    /// The algorithm's wire value.
    let algorithm: String
    /// The auth data, exactly as returned.
    let authData: JSONObject
    /// The number of keys the server holds in it.
    let count: Int64

    /// A version from its parts.
    init(version: BackupVersionID, algorithm: String, authData: JSONObject, count: Int64) {
        self.version = version
        self.algorithm = algorithm
        self.authData = authData
        self.count = count
    }

    /// The version a `GET /room_keys/version` response describes.
    init(_ response: GetRoomKeysVersionCurrentResponse) {
        self.init(version: response.version, algorithm: response.algorithm.wireValue, authData: response.authData, count: response.count)
    }

    /// Decodes `{version, algorithm, auth_data, count}`.
    package init(json: JSONView) throws(JSONDecodingError) {
        version = try json.decode(BackupVersionID.self, at: "version")
        algorithm = try json.decode(String.self, at: "algorithm")
        authData = try json.decode(JSONObject.self, at: "auth_data")
        count = try json.decode(Int64.self, at: "count")
    }

    /// Encodes `{version, algorithm, auth_data, count}`.
    package func jsonValue() -> JSONValue {
        ["version": version.jsonValue(), "algorithm": .string(algorithm), "auth_data": .object(authData), "count": .number(JSONNumber(count))]
    }

    /// The `public_key` of the auth data, when it is a string.
    var publicKey: String? {
        if case .some(.string(let key)) = authData["public_key"] {
            return key
        }
        return nil
    }
}
