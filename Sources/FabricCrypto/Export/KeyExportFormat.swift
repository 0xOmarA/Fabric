internal import CryptoKit
internal import FabricCore

/// The constants and key derivation of the key export file (spec "Key exports"; EI 1.3, 1.31).
///
/// ```
/// -----BEGIN MEGOLM SESSION DATA-----
/// Base64( 0x01 | salt (16) | IV (16) | rounds (u32 BE) | AES-256-CTR(JSON array) | HMAC-SHA-256 (32) )
/// -----END MEGOLM SESSION DATA-----
/// ```
///
/// PBKDF2-HMAC-SHA-512 of the passphrase derives 64 bytes: the AES key, then the HMAC key. The HMAC covers
/// everything before it.
enum KeyExportFormat {
    /// The armour line before the Base64.
    static let header: [UInt8] = Array("-----BEGIN MEGOLM SESSION DATA-----".utf8)
    /// The armour line after the Base64.
    static let footer: [UInt8] = Array("-----END MEGOLM SESSION DATA-----".utf8)
    /// The format version byte.
    static let version: UInt8 = 0x01
    /// Version, salt, IV and round count.
    static let payloadHeaderLength = 1 + 16 + 16 + 4
    /// The HMAC trailer.
    static let macLength = 32
    /// The round count Fabric writes (EI 1.3).
    static let exportRounds = 500_000
    /// The largest round count accepted on import, so a crafted file cannot stall the import (EI 1.3).
    static let maximumImportRounds = 10_000_000
    /// Base64 characters per line of a written file.
    static let lineLength = 76

    /// Whether `byte` is whitespace the armour may contain between and around lines.
    static func isWhitespace(_ byte: UInt8) -> Bool {
        byte == 0x20 || byte == 0x09 || byte == 0x0A || byte == 0x0D
    }
}

/// The parsed fixed-size start of the payload.
struct KeyExportHeader: Sendable, Equatable {
    /// The 37 header bytes as read, which the HMAC covers.
    let bytes: [UInt8]
    /// The PBKDF2 salt.
    let salt: [UInt8]
    /// The AES-CTR initial counter block.
    let iv: AESBlock
    /// The PBKDF2 round count.
    let rounds: PBKDF2Rounds

    /// Parses and validates the version and the round count.
    init(_ bytes: [UInt8]) throws(KeyExportError) {
        guard bytes.first == KeyExportFormat.version else {
            throw .unsupportedVersion(bytes.first ?? 0)
        }
        let count = bytes.dropFirst(33).prefix(4).reduce(0) { ($0 << 8) | Int($1) }
        guard (1...KeyExportFormat.maximumImportRounds).contains(count) else {
            throw .roundsOutOfRange(count)
        }
        do {
            iv = try AESBlock(Array(bytes.dropFirst(17).prefix(16)))
            rounds = try PBKDF2Rounds(count)
        } catch {
            throw .cipher(error)
        }
        self.bytes = bytes
        salt = Array(bytes.dropFirst(1).prefix(16))
    }

    /// Builds the header of a new file.
    init(salt: [UInt8], iv: AESBlock, rounds: PBKDF2Rounds) {
        let count = (0..<4).reversed().map { UInt8(truncatingIfNeeded: rounds.value >> (8 * UInt32($0))) }
        bytes = [KeyExportFormat.version] + salt + iv.bytes + count
        self.salt = salt
        self.iv = iv
        self.rounds = rounds
    }
}

/// The AES and HMAC keys a passphrase derives for one file. Unloggable (backbone 7.3).
struct KeyExportKeys: Sendable, CustomReflectable {
    /// The AES-256 key K.
    let aes: AES256Key
    /// The HMAC-SHA-256 key K'.
    let mac: SecretBytes

    /// PBKDF2-HMAC-SHA-512 of the passphrase's UTF-8 bytes, split into K and K'.
    init(passphrase: SecretBytes, header: KeyExportHeader) throws(KeyExportError) {
        do {
            let derived = try PBKDF2.sha512(password: passphrase, salt: header.salt, rounds: header.rounds, length: 64)
            aes = try AES256Key(derived.withSecretBytes { SecretBytes(Array($0.prefix(32))) })
            mac = derived.withSecretBytes { SecretBytes(Array($0.dropFirst(32))) }
        } catch {
            throw .cipher(error)
        }
    }

    /// An empty mirror: reflection shows only the type name (backbone 7.3).
    var customMirror: Mirror { Mirror(self, children: []) }
}

/// HMAC-SHA-256 computed over a stream, for the file trailer.
struct StreamingHMAC {
    /// CryptoKit's incremental HMAC.
    private var hmac: HMAC<SHA256>

    /// Starts an HMAC under `key`.
    init(key: SecretBytes) {
        hmac = key.withSecretBytes { HMAC<SHA256>(key: SymmetricKey(data: $0)) }
    }

    /// Adds bytes.
    mutating func update(_ bytes: [UInt8]) {
        hmac.update(data: bytes)
    }

    /// The tag.
    func finalize() -> [UInt8] {
        Array(hmac.finalize())
    }
}

/// Why writing or reading a key export failed.
package enum KeyExportError: Error, Sendable, Equatable {
    /// The text does not start with the `BEGIN MEGOLM SESSION DATA` line.
    case missingHeader
    /// The text ends before the `END MEGOLM SESSION DATA` line, or something follows it.
    case malformedFooter
    /// The text between the armour lines is not Base64.
    case invalidBase64
    /// The format version is not 1.
    case unsupportedVersion(UInt8)
    /// The round count is outside 1 to 10,000,000.
    case roundsOutOfRange(Int)
    /// The payload is shorter than its header and trailer.
    case truncated
    /// The HMAC does not match: a wrong passphrase or an altered file.
    case badMac
    /// The second pass read other bytes than the verified first pass.
    case changedSinceVerification
    /// The decrypted text is not a JSON array.
    case malformedPlaintext
    /// The plaintext passed 2^64 bytes.
    case tooLarge
    /// AES or PBKDF2 failed.
    case cipher(CipherError)
}
