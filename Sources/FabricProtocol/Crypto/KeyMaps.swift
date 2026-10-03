package import FabricCore
package import FabricJSON

/// A key identifier, `algorithm:identifier`, as used in the `keys` and `signatures` maps of key objects.
///
/// Device keys are named `ed25519:<device_id>`, cross-signing keys `ed25519:<public key>`, one-time keys
/// `signed_curve25519:<key id>`. The identifier is everything after the first colon and may itself hold
/// colons.
package struct KeyID: Sendable, Hashable {
    /// The part before the first colon.
    package let algorithm: KeyAlgorithm
    /// The part after the first colon: a device ID, a public key or a key counter.
    package let identifier: String

    /// A key identifier from its parts.
    package init(algorithm: KeyAlgorithm, identifier: String) {
        self.algorithm = algorithm
        self.identifier = identifier
    }

    /// Parses `algorithm:identifier`; fails when there is no colon.
    package init(parsing text: String) throws(KeyIDError) {
        guard let colon = text.firstIndex(of: ":") else {
            throw .missingColon(text)
        }
        algorithm = KeyAlgorithm(wireValue: String(text[..<colon]))
        identifier = String(text[text.index(after: colon)...])
    }

    /// The `algorithm:identifier` text.
    package var wireValue: String {
        "\(algorithm.wireValue):\(identifier)"
    }
}

/// Why a key identifier could not be parsed.
package enum KeyIDError: Error, Sendable, Equatable {
    /// The text has no colon between algorithm and identifier.
    case missingColon(String)
}

/// The algorithm part of a key ID, and the algorithm of a key.
package enum KeyAlgorithm: OpenStringEnum {
    /// `ed25519`: a signing key.
    case ed25519
    /// `curve25519`: an identity or one-time key.
    case curve25519
    /// `signed_curve25519`: a one-time or fallback key with a signature.
    case signedCurve25519
    /// An algorithm Fabric does not know.
    case unknown(String)

    /// The known algorithms.
    package static var knownCases: [KeyAlgorithm] { [.ed25519, .curve25519, .signedCurve25519] }

    /// The wire value.
    package var wireValue: String {
        switch self {
        case .ed25519: "ed25519"
        case .curve25519: "curve25519"
        case .signedCurve25519: "signed_curve25519"
        case .unknown(let value): value
        }
    }
}

/// A JSON object from key IDs to Base64 strings: the `keys` of a device or cross-signing key, the
/// signatures of one user, the `sender_claimed_keys` of a session.
///
/// Entries stay in the order received. A key that is not a valid key ID fails the whole map, because a
/// key object with a nameless key cannot be verified.
package struct KeyMap: JSONCodable, Sendable, Hashable {
    /// The entries in order.
    package var entries: [KeyMapEntry]

    /// A map of entries.
    package init(entries: [KeyMapEntry]) {
        self.entries = entries
    }

    /// Decodes the map; every key must be a key ID and every value a string.
    package init(json: JSONView) throws(JSONDecodingError) {
        var entries: [KeyMapEntry] = []
        for member in try json.members() {
            let id: KeyID
            do {
                id = try KeyID(parsing: member.key.rawValue)
            } catch {
                let violation = JSONConstraintViolation(rule: "keyId.missingColon")
                throw JSONDecodingError(path: [.key(member.key)], failure: .constraint(violation))
            }
            do {
                entries.append(KeyMapEntry(id: id, value: try member.value.string()))
            } catch {
                throw error.prefixed(with: .key(member.key))
            }
        }
        self.entries = entries
    }

    /// Encodes the map.
    package func jsonValue() -> JSONValue {
        let members = entries.map { JSONObject.Member(key: JSONKey($0.id.wireValue), value: .string($0.value)) }
        return .object(JSONObject(members: members))
    }

    /// The value of the first entry with this ID.
    package subscript(id: KeyID) -> String? {
        entries.first { $0.id == id }?.value
    }

    /// The value of the first entry whose key ID has this algorithm.
    package func first(algorithm: KeyAlgorithm) -> String? {
        entries.first { $0.id.algorithm == algorithm }?.value
    }
}

/// One entry of a `KeyMap`.
package struct KeyMapEntry: Sendable, Hashable {
    /// The key ID.
    package let id: KeyID
    /// The Base64 key or signature.
    package let value: String

    /// An entry.
    package init(id: KeyID, value: String) {
        self.id = id
        self.value = value
    }
}

/// The `signatures` object of a signed key object: user ID to the signatures that user's keys made.
package struct Signatures: JSONCodable, Sendable, Hashable {
    /// The signers in order.
    package var signers: [SignaturesBySigner]

    /// A signature set.
    package init(signers: [SignaturesBySigner]) {
        self.signers = signers
    }

    /// Decodes the object; every key must be a user ID and every value a key map.
    package init(json: JSONView) throws(JSONDecodingError) {
        var signers: [SignaturesBySigner] = []
        for member in try json.members() {
            let user: UserId
            do {
                user = try UserId(member.key.rawValue)
            } catch {
                let violation = JSONConstraintViolation(rule: "identifier.userId.invalid")
                throw JSONDecodingError(path: [.key(member.key)], failure: .constraint(violation))
            }
            do {
                signers.append(SignaturesBySigner(userId: user, signatures: try KeyMap(json: member.value)))
            } catch {
                throw error.prefixed(with: .key(member.key))
            }
        }
        self.signers = signers
    }

    /// Encodes the signature set.
    package func jsonValue() -> JSONValue {
        .object(
            JSONObject(
                members: signers.map {
                    JSONObject.Member(key: JSONKey($0.userId.rawValue), value: $0.signatures.jsonValue())
                }))
    }

    /// The signature `user` made with `key`, when present.
    package func signature(by user: UserId, key: KeyID) -> String? {
        signers.first { $0.userId == user }?.signatures[key]
    }
}

/// The signatures one user's keys made over an object.
package struct SignaturesBySigner: Sendable, Hashable {
    /// The signing user.
    package let userId: UserId
    /// The signatures by key ID.
    package let signatures: KeyMap

    /// A signer's signatures.
    package init(userId: UserId, signatures: KeyMap) {
        self.userId = userId
        self.signatures = signatures
    }
}
