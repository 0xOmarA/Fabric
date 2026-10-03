import FabricJSON

/// The parameters of an `m.sas.v1` start: what the starting side offers.
package struct SasStart: Sendable, Hashable {
    /// The key agreement protocols the sender supports.
    package var keyAgreementProtocols: [SasKeyAgreementProtocol]
    /// The hash algorithms the sender supports.
    package var hashes: [SasHash]
    /// The MAC methods the sender supports.
    package var messageAuthenticationCodes: [SasMessageAuthenticationCode]
    /// The ways of showing the short authentication string the sender supports.
    package var shortAuthenticationStrings: [SasShortAuthenticationString]

    /// SAS start parameters.
    package init(
        keyAgreementProtocols: [SasKeyAgreementProtocol], hashes: [SasHash],
        messageAuthenticationCodes: [SasMessageAuthenticationCode],
        shortAuthenticationStrings: [SasShortAuthenticationString]
    ) {
        self.keyAgreementProtocols = keyAgreementProtocols
        self.hashes = hashes
        self.messageAuthenticationCodes = messageAuthenticationCodes
        self.shortAuthenticationStrings = shortAuthenticationStrings
    }

    /// Reads the members; all four lists are required.
    static func read(from fields: inout ContentFields) throws(JSONDecodingError) -> SasStart {
        SasStart(
            keyAgreementProtocols: try fields.required("key_agreement_protocols", as: [SasKeyAgreementProtocol].self),
            hashes: try fields.required("hashes", as: [SasHash].self),
            messageAuthenticationCodes: try fields.required(
                "message_authentication_codes", as: [SasMessageAuthenticationCode].self),
            shortAuthenticationStrings: try fields.required(
                "short_authentication_string", as: [SasShortAuthenticationString].self))
    }

    /// Writes the members.
    func write(into writer: inout ContentWriter) {
        writer.write("key_agreement_protocols", keyAgreementProtocols)
        writer.write("hashes", hashes)
        writer.write("message_authentication_codes", messageAuthenticationCodes)
        writer.write("short_authentication_string", shortAuthenticationStrings)
    }
}

/// An `m.key.verification.accept`: the accepting side's choices and its commitment to its key.
package struct SasAccept: Sendable, Hashable {
    /// The chosen key agreement protocol.
    package var keyAgreementProtocol: SasKeyAgreementProtocol
    /// The chosen hash.
    package var hash: SasHash
    /// The chosen MAC method.
    package var messageAuthenticationCode: SasMessageAuthenticationCode
    /// The chosen ways of showing the short authentication string.
    package var shortAuthenticationStrings: [SasShortAuthenticationString]
    /// The hash of the accepting side's ephemeral key and the start event, as unpadded Base64.
    package var commitment: String

    /// An accept.
    package init(
        keyAgreementProtocol: SasKeyAgreementProtocol, hash: SasHash,
        messageAuthenticationCode: SasMessageAuthenticationCode,
        shortAuthenticationStrings: [SasShortAuthenticationString], commitment: String
    ) {
        self.keyAgreementProtocol = keyAgreementProtocol
        self.hash = hash
        self.messageAuthenticationCode = messageAuthenticationCode
        self.shortAuthenticationStrings = shortAuthenticationStrings
        self.commitment = commitment
    }

    /// Reads the members; all five are required.
    static func read(from fields: inout ContentFields) throws(JSONDecodingError) -> SasAccept {
        SasAccept(
            keyAgreementProtocol: try fields.required("key_agreement_protocol", as: SasKeyAgreementProtocol.self),
            hash: try fields.required("hash", as: SasHash.self),
            messageAuthenticationCode: try fields.required(
                "message_authentication_code", as: SasMessageAuthenticationCode.self),
            shortAuthenticationStrings: try fields.required(
                "short_authentication_string", as: [SasShortAuthenticationString].self),
            commitment: try fields.required("commitment", as: String.self))
    }

    /// Writes the members.
    func write(into writer: inout ContentWriter) {
        writer.write("key_agreement_protocol", keyAgreementProtocol)
        writer.write("hash", hash)
        writer.write("message_authentication_code", messageAuthenticationCode)
        writer.write("short_authentication_string", shortAuthenticationStrings)
        writer.write("commitment", commitment)
    }
}

/// An `m.key.verification.key`: an ephemeral Curve25519 public key.
package struct SasKey: Sendable, Hashable {
    /// The key as unpadded Base64.
    package var key: String

    /// A key message.
    package init(key: String) {
        self.key = key
    }
}

/// An `m.key.verification.mac`: the MACs over the keys being verified.
package struct SasMac: Sendable, Hashable {
    /// The MAC of each key by key ID.
    package var mac: KeyMap
    /// The MAC of the sorted list of key IDs, as unpadded Base64.
    package var keys: String

    /// A MAC message.
    package init(mac: KeyMap, keys: String) {
        self.mac = mac
        self.keys = keys
    }

    /// Reads the members; both are required.
    static func read(from fields: inout ContentFields) throws(JSONDecodingError) -> SasMac {
        SasMac(
            mac: try fields.required("mac", as: KeyMap.self),
            keys: try fields.required("keys", as: String.self))
    }

    /// Writes the members.
    func write(into writer: inout ContentWriter) {
        writer.write("mac", mac)
        writer.write("keys", keys)
    }
}

/// A SAS key agreement protocol.
package enum SasKeyAgreementProtocol: OpenStringEnum {
    /// `curve25519-hkdf-sha256`.
    case curve25519HkdfSha256
    /// `curve25519`, the older protocol.
    case curve25519
    /// A protocol Fabric does not know.
    case unknown(String)

    /// The known protocols.
    package static var knownCases: [SasKeyAgreementProtocol] { [.curve25519HkdfSha256, .curve25519] }

    /// The wire value.
    package var wireValue: String {
        switch self {
        case .curve25519HkdfSha256: "curve25519-hkdf-sha256"
        case .curve25519: "curve25519"
        case .unknown(let value): value
        }
    }
}

/// A SAS hash algorithm.
package enum SasHash: OpenStringEnum {
    /// `sha256`.
    case sha256
    /// A hash Fabric does not know.
    case unknown(String)

    /// The known hashes.
    package static var knownCases: [SasHash] { [.sha256] }

    /// The wire value.
    package var wireValue: String {
        switch self {
        case .sha256: "sha256"
        case .unknown(let value): value
        }
    }
}

/// A SAS MAC method.
package enum SasMessageAuthenticationCode: OpenStringEnum {
    /// `hkdf-hmac-sha256.v2`, the current method.
    case hkdfHmacSha256V2
    /// `hkdf-hmac-sha256`, the older method with a known Base64 flaw.
    case hkdfHmacSha256
    /// `hmac-sha256`, the oldest method.
    case hmacSha256
    /// A method Fabric does not know.
    case unknown(String)

    /// The known methods.
    package static var knownCases: [SasMessageAuthenticationCode] { [.hkdfHmacSha256V2, .hkdfHmacSha256, .hmacSha256] }

    /// The wire value.
    package var wireValue: String {
        switch self {
        case .hkdfHmacSha256V2: "hkdf-hmac-sha256.v2"
        case .hkdfHmacSha256: "hkdf-hmac-sha256"
        case .hmacSha256: "hmac-sha256"
        case .unknown(let value): value
        }
    }
}

/// A way of showing the short authentication string.
package enum SasShortAuthenticationString: OpenStringEnum {
    /// `decimal`: three four-digit numbers.
    case decimal
    /// `emoji`: seven emoji.
    case emoji
    /// A way Fabric does not know.
    case unknown(String)

    /// The known ways.
    package static var knownCases: [SasShortAuthenticationString] { [.decimal, .emoji] }

    /// The wire value.
    package var wireValue: String {
        switch self {
        case .decimal: "decimal"
        case .emoji: "emoji"
        case .unknown(let value): value
        }
    }
}
