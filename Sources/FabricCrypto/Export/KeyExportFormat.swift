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
    /// Version, salt, IV and round count: the 37 bytes of `KeyExportHeaderBytes`.
    static let payloadHeaderLength = KeyExportHeaderBytes.count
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

/// The 37 bytes of a payload header: version (1), salt (16), IV (16) and round count (4, big-endian).
///
/// Fixed-length so that `KeyExportHeader` can only ever parse a complete header: `KeyExportPayload` builds
/// one only once it has collected every header byte, and a payload that ends earlier is `truncated`.
typealias KeyExportHeaderBytes = InlineArray<37, UInt8>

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
    ///
    /// The input's type fixes its length at 37, so a short read cannot reach the field slicing below and
    /// `unsupportedVersion` always carries the byte the file holds.
    init(_ header: KeyExportHeaderBytes) throws(KeyExportError) {
        guard header[0] == KeyExportFormat.version else {
            throw .unsupportedVersion(header[0])
        }
        let count = (33..<37).reduce(0) { ($0 << 8) | Int(header[$1]) }
        guard (1...KeyExportFormat.maximumImportRounds).contains(count) else {
            throw .roundsOutOfRange(count)
        }
        do {
            iv = try AESBlock((17..<33).map { header[$0] })
            rounds = try PBKDF2Rounds(count)
        } catch {
            throw .cipher(error)
        }
        bytes = header.byteArray
        salt = (1..<17).map { header[$0] }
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

/// Conversions between the fixed-length header and the growable buffers the payload stream uses.
extension KeyExportHeaderBytes {
    /// The header from exactly 37 collected bytes, or `nil` for any other count, so `KeyExportPayload`
    /// releases a header only once every byte of it has arrived.
    init?(exactly collected: [UInt8]) {
        guard collected.count == Self.count else {
            return nil
        }
        self.init(repeating: 0)
        zip(indices, collected).forEach { self[$0] = $1 }
    }

    /// The bytes as an array, for the HMAC and for comparing the second pass's header with the first's.
    var byteArray: [UInt8] {
        indices.map { self[$0] }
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
