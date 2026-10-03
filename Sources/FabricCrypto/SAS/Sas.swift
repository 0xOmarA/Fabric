package import FabricCore

/// The arithmetic of Short Authentication String verification, `m.sas.v1` (spec "SAS verification"; EI 1.3,
/// 1.24).
///
/// FabricE2EE's verification machine owns the flow and its persisted phases; this type holds only the pure
/// steps: the hash commitment carried by `m.key.verification.accept`, the shared secret from the two
/// ephemeral keys, the emoji and decimal codes and, in `SasMac.swift`, the MACs. Nothing here keeps state,
/// so a flow resumed in another process after a handover (the ephemeral private key is persisted sealed)
/// computes the same values from the same inputs.
///
/// ```swift
/// let secret = try Sas.establish(ourEphemeral, theirEphemeral)
/// let code = Sas.emoji(secret, exchange: exchange, agreement: .curve25519HkdfSha256)
/// ```
package enum Sas {
    /// The commitment the accepting device sends: the unpadded Base64 SHA-256 of its ephemeral public key
    /// (as unpadded Base64) followed by the canonical JSON of the `m.key.verification.start` content.
    ///
    /// The caller passes the canonical bytes (`CanonicalJSON.encode`) of the start content exactly as the
    /// starting device sent it, unknown fields included, because the starting device hashes what it sent.
    package static func commitment(publicKey: Curve25519PublicKey, canonicalStartContent: [UInt8]) -> String {
        Base64.encode(SHA256Digest.hash(Array(publicKey.base64.utf8) + canonicalStartContent))
    }

    /// Whether a received commitment is the one `publicKey` and the start content produce; a mismatch is
    /// the `m.mismatched_commitment` cancellation.
    package static func commitmentMatches(
        _ received: String, publicKey: Curve25519PublicKey, canonicalStartContent: [UInt8]
    ) -> ByteEquality {
        ConstantTime.equal(
            Array(received.utf8), Array(commitment(publicKey: publicKey, canonicalStartContent: canonicalStartContent).utf8))
    }

    /// The X25519 agreement of our ephemeral private key with the peer's ephemeral public key, refusing a
    /// non-contributory result exactly as vodozemac's `Sas.diffie_hellman` refuses it.
    package static func establish(_ ours: Curve25519PrivateKey, _ theirs: Curve25519PublicKey) throws(SasError)
        -> SasSharedSecret
    {
        do {
            return SasSharedSecret(try KeyAgreement.agree(ours, theirs))
        } catch {
            throw .nonContributoryKey
        }
    }

    /// The seven emoji of the `emoji` method: the first 42 bits of six HKDF bytes, in groups of six bits,
    /// each naming an entry of the generated table.
    package static func emoji(_ secret: SasSharedSecret, exchange: SasExchange, agreement: SasKeyAgreement)
        -> SasEmojiCode
    {
        SasEmojiCode(bytes: bytes(secret, info: exchange.info(for: agreement)))
    }

    /// The three numbers of the `decimal` method: three 13-bit groups of five HKDF bytes, each plus 1000.
    package static func decimals(_ secret: SasSharedSecret, exchange: SasExchange, agreement: SasKeyAgreement)
        -> SasDecimalCode
    {
        SasDecimalCode(bytes: bytes(secret, info: exchange.info(for: agreement)))
    }

    /// The first `count` bytes of HKDF-SHA-256 over the shared secret with no salt, as the fixed-length
    /// input the code types require.
    ///
    /// HKDF's expansion of a longer output starts with the shorter one, so one 32-byte expansion serves
    /// every SAS length; the bytes are public once shown on screen. The only instantiations are the six
    /// emoji bytes and the five decimal bytes, both shorter than the 32-byte expansion, so the zip writes
    /// every element and none keeps its initial zero.
    private static func bytes<let count: Int>(_ secret: SasSharedSecret, info: [UInt8]) -> InlineArray<count, UInt8> {
        HKDF.sha256(input: secret.bytes, salt: .zero, info: info, length: .key).withSecretBytes { derived in
            var prefix = InlineArray<count, UInt8>(repeating: 0)
            zip(prefix.indices, derived).forEach { prefix[$0] = $1 }
            return prefix
        }
    }
}

/// The secret both devices derive from their ephemeral keys; it never leaves FabricCrypto, never prints and
/// is not persisted (the ephemeral private key is, and recomputes it).
package struct SasSharedSecret: Sendable, CustomReflectable {
    /// The 32-byte X25519 output.
    let bytes: SecretBytes

    /// Wraps an agreement output.
    init(_ bytes: SecretBytes) {
        self.bytes = bytes
    }

    /// An empty mirror: reflection shows only the type name (backbone 7.3).
    package var customMirror: Mirror { Mirror(self, children: []) }
}

/// The key agreement protocols Fabric can run (the `key_agreement_protocol` of the accept message).
///
/// They differ only in the HKDF info of the SAS bytes. `curve25519-hkdf-sha256` is preferred; the deprecated
/// `curve25519` is accepted from a peer that offers nothing else (EI 1.24).
package enum SasKeyAgreement: Sendable, Equatable, CaseIterable {
    /// `curve25519-hkdf-sha256`: the info names both ephemeral keys.
    case curve25519HkdfSha256
    /// `curve25519`: the deprecated info without the keys and without separators.
    case curve25519
}

/// One side of a SAS exchange: the device and the ephemeral key it sent in `m.key.verification.key`.
package struct SasParty: Sendable, Equatable {
    /// The user who owns the device.
    package let userId: UserId
    /// The device.
    package let deviceId: DeviceId
    /// The ephemeral public key the device sent.
    package let ephemeralKey: Curve25519PublicKey

    /// A party.
    package init(userId: UserId, deviceId: DeviceId, ephemeralKey: Curve25519PublicKey) {
        self.userId = userId
        self.deviceId = deviceId
        self.ephemeralKey = ephemeralKey
    }
}

/// The facts that bind the SAS to one flow: who sent `m.key.verification.start`, who sent
/// `m.key.verification.accept`, and the flow ID (the to-device `transaction_id` or the in-room request's
/// event ID).
package struct SasExchange: Sendable, Equatable {
    /// The device that sent the start message.
    package let starter: SasParty
    /// The device that sent the accept message.
    package let accepter: SasParty
    /// The flow ID as sent on the wire.
    package let flowId: String

    /// An exchange.
    package init(starter: SasParty, accepter: SasParty, flowId: String) {
        self.starter = starter
        self.accepter = accepter
        self.flowId = flowId
    }

    /// The HKDF info of the SAS bytes for a key agreement protocol (spec "SAS HKDF calculation").
    func info(for agreement: SasKeyAgreement) -> [UInt8] {
        let parts =
            switch agreement {
            case .curve25519HkdfSha256:
                [
                    "MATRIX_KEY_VERIFICATION_SAS|", starter.userId.rawValue, "|", starter.deviceId.rawValue, "|",
                    starter.ephemeralKey.base64, "|", accepter.userId.rawValue, "|", accepter.deviceId.rawValue, "|",
                    accepter.ephemeralKey.base64, "|", flowId,
                ]
            case .curve25519:
                [
                    "MATRIX_KEY_VERIFICATION_SAS", starter.userId.rawValue, starter.deviceId.rawValue,
                    accepter.userId.rawValue, accepter.deviceId.rawValue, flowId,
                ]
            }
        return Array(parts.joined().utf8)
    }
}

/// The seven emoji both users compare.
package struct SasEmojiCode: Sendable, Hashable {
    /// The table indices, each 0 to 63, in display order.
    package let indices: [Int]

    /// The number of emoji shown.
    package static let length = 7

    /// The indices from six bytes: the first 42 of their 48 bits in seven groups of six, most significant
    /// first, as the spec's `emoji` method splits them.
    ///
    /// The input's type fixes its length at six, so bytes of any other length cannot become a code.
    package init(bytes: InlineArray<6, UInt8>) {
        let bits = bytes.bigEndianValue
        indices = (0..<Self.length).map { Int((bits >> UInt64(42 - 6 * $0)) & 0x3F) }
    }

    /// The emoji with their names, in display order.
    package var emoji: [SasEmoji] {
        indices.compactMap { index in SasEmojiTable.entries.first { $0.number == index } }
    }
}

/// The three four-digit numbers both users compare, each 1000 to 9191.
package struct SasDecimalCode: Sendable, Hashable {
    /// The first number.
    package let first: Int
    /// The second number.
    package let second: Int
    /// The third number.
    package let third: Int

    /// The numbers from five bytes B0 to B4: the first 39 of their 40 bits in three groups of 13, most
    /// significant first, each plus 1000, which is the bit layout of the spec's `decimal` method.
    ///
    /// The input's type fixes its length at five, so bytes of any other length cannot become a code.
    package init(bytes: InlineArray<5, UInt8>) {
        let bits = bytes.bigEndianValue
        first = Int((bits >> 27) & 0x1FFF) + 1000
        second = Int((bits >> 14) & 0x1FFF) + 1000
        third = Int((bits >> 1) & 0x1FFF) + 1000
    }
}

/// The byte arithmetic shared by the two SAS code types, which slice bit groups out of fixed-length input.
extension InlineArray where Element == UInt8 {
    /// The bytes read as one big-endian unsigned integer, so the SAS codes slice bit groups with shifts.
    ///
    /// The SAS inputs are at most six bytes; a longer array would keep only its last eight bytes, as the
    /// shifts drop the high bits rather than trapping.
    fileprivate var bigEndianValue: UInt64 {
        indices.reduce(UInt64(0)) { value, index in (value << 8) | UInt64(self[index]) }
    }
}

/// Why a SAS step failed.
package enum SasError: Error, Sendable, Equatable {
    /// The peer's ephemeral key produced an all-zero shared secret.
    case nonContributoryKey
}
