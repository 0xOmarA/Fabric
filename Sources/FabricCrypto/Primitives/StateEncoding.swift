internal import FabricCore

/// Writes the binary layout of a persisted crypto state (EI 1.3: Fabric's own versioned encoding, never a
/// libolm pickle).
///
/// The output is secret and leaves only as `SecretBytes`; the sealed-column codec (DC) encrypts it and the
/// crypto-state codec (FabricE2EE) adds the per-row codec version around it. Integers are big-endian;
/// variable-length parts are preceded by a one-byte count, because every list in these states has a small
/// fixed bound.
struct StateWriter {
    /// The bytes written so far.
    private var buffer: [UInt8] = []

    /// Starts a state of the given format version.
    init(format: UInt8) {
        buffer = [format]
    }

    /// Appends one byte.
    mutating func append(byte: UInt8) {
        buffer.append(byte)
    }

    /// Appends a big-endian 32-bit integer.
    mutating func append(_ value: UInt32) {
        buffer.append(contentsOf: (0..<4).reversed().map { UInt8(truncatingIfNeeded: value >> ($0 * 8)) })
    }

    /// Appends a big-endian 64-bit integer.
    mutating func append(_ value: UInt64) {
        buffer.append(contentsOf: (0..<8).reversed().map { UInt8(truncatingIfNeeded: value >> ($0 * 8)) })
    }

    /// Appends public bytes of a length the reader knows.
    mutating func append(fixed bytes: [UInt8]) {
        buffer.append(contentsOf: bytes)
    }

    /// Appends secret bytes of a length the reader knows.
    mutating func append(secret: SecretBytes) {
        secret.withSecretBytes { buffer.append(contentsOf: $0) }
    }

    /// The finished state; the working buffer is cleared.
    mutating func finish() -> SecretBytes {
        defer { buffer.replaceSubrange(buffer.indices, with: repeatElement(0, count: buffer.count)) }
        return SecretBytes(buffer)
    }
}

/// Reads a layout written by `StateWriter`, refusing short input, unknown formats and trailing bytes.
struct StateReader {
    /// The encoded state.
    private let bytes: [UInt8]
    /// The next unread position.
    private var position = 0

    /// Reads `encoded`, whose first byte must be `format`.
    init(_ encoded: SecretBytes, format: UInt8) throws(CryptoStateDecodingError) {
        bytes = encoded.withSecretBytes { $0 }
        let found = try byte()
        guard found == format else {
            throw .unknownFormat(found)
        }
    }

    /// One byte.
    mutating func byte() throws(CryptoStateDecodingError) -> UInt8 {
        guard position < bytes.count else {
            throw .truncated
        }
        defer { position += 1 }
        return bytes[position]
    }

    /// A big-endian 32-bit integer.
    mutating func uint32() throws(CryptoStateDecodingError) -> UInt32 {
        try fixed(4).reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
    }

    /// A big-endian 64-bit integer.
    mutating func uint64() throws(CryptoStateDecodingError) -> UInt64 {
        try fixed(8).reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
    }

    /// `count` public bytes.
    mutating func fixed(_ count: Int) throws(CryptoStateDecodingError) -> [UInt8] {
        guard bytes.count - position >= count else {
            throw .truncated
        }
        defer { position += count }
        return Array(bytes[position..<position + count])
    }

    /// `count` secret bytes.
    mutating func secret(_ count: Int) throws(CryptoStateDecodingError) -> SecretBytes {
        var read = try fixed(count)
        defer { read.replaceSubrange(read.indices, with: repeatElement(0, count: read.count)) }
        return SecretBytes(read)
    }

    /// Refuses bytes after the end of the layout.
    func finish() throws(CryptoStateDecodingError) {
        guard position == bytes.count else {
            throw .trailingBytes
        }
    }
}

/// Why a persisted crypto state does not decode; the store treats it as a corrupt row.
package enum CryptoStateDecodingError: Error, Sendable, Equatable {
    /// The first byte names a layout this build does not know.
    case unknownFormat(UInt8)
    /// The encoding ends early.
    case truncated
    /// Bytes remain after the layout ends.
    case trailingBytes
    /// A tag byte outside its enumeration.
    case invalidTag(UInt8)
    /// A list longer than the protocol allows.
    case limitExceeded
    /// A stored key fails validation.
    case invalidKey(KeyValidationError)
}
