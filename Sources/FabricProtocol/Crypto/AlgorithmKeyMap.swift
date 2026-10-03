package import FabricJSON

/// A JSON object from algorithm names to Base64 keys: `recipient_keys` and `keys` of an Olm payload and
/// the `sender_claimed_keys` of a session, such as `{"ed25519": "<key>"}`.
package struct AlgorithmKeyMap: JSONCodable, Sendable, Hashable {
    /// The entries in order.
    package var entries: [AlgorithmKeyEntry]

    /// A map of entries.
    package init(entries: [AlgorithmKeyEntry]) {
        self.entries = entries
    }

    /// Decodes the map; every value must be a string.
    package init(json: JSONView) throws(JSONDecodingError) {
        var entries: [AlgorithmKeyEntry] = []
        for member in try json.members() {
            do {
                let key = try member.value.string()
                entries.append(AlgorithmKeyEntry(algorithm: KeyAlgorithm(wireValue: member.key.rawValue), key: key))
            } catch {
                throw error.prefixed(with: .key(member.key))
            }
        }
        self.entries = entries
    }

    /// Encodes the map.
    package func jsonValue() -> JSONValue {
        let members = entries.map { JSONObject.Member(key: JSONKey($0.algorithm.wireValue), value: .string($0.key)) }
        return .object(JSONObject(members: members))
    }

    /// The key of this algorithm, when present.
    package subscript(algorithm: KeyAlgorithm) -> String? {
        entries.first { $0.algorithm == algorithm }?.key
    }
}

/// One entry of an `AlgorithmKeyMap`.
package struct AlgorithmKeyEntry: Sendable, Hashable {
    /// The key's algorithm.
    package let algorithm: KeyAlgorithm
    /// The key as Base64.
    package let key: String

    /// An entry.
    package init(algorithm: KeyAlgorithm, key: String) {
        self.algorithm = algorithm
        self.key = key
    }
}
