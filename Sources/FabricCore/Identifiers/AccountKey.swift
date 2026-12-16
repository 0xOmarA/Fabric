package import FabricJSON

/// The key of one account's directory and stores: the first 32 hex digits of SHA-256(user ID, 0x00,
/// device ID) (backbone 3.1). A new device login is a new key; a store is bound to one (user, device)
/// forever (Law 10). EI derives it with FabricCrypto; this type validates and carries it.
package struct AccountKey: ByteIdentified, JSONCodable {
    /// The 32 lower-case hex digits.
    package let rawValue: String

    /// Validates 32 lower-case hex digits.
    package init(_ rawValue: String) throws(IdentifierError) {
        guard Hexadecimal.isLowercase(rawValue, digits: 32) else {
            throw .invalidFormat
        }
        self.rawValue = rawValue
    }

    /// Decodes an account key from a JSON string.
    package init(json: JSONView) throws(JSONDecodingError) {
        self = try IdentifierDecoding.decode(json, kind: "accountKey") { text throws(IdentifierError) in try AccountKey(text) }
    }
}
