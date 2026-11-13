internal import CryptoKit
internal import FabricCore
package import FabricJSON

/// Random access into one attachment's ciphertext (AA 7.7, CR-W12-60): AES-256-CTR decrypts any range on its own, so
/// an image decoder can read staged ciphertext by range as if it were the plaintext, and no plaintext copy of the file
/// is ever written. The file's hash is checked once, before the first range is handed out, so a decoder never reads
/// bytes the staging did not write.
///
/// ```swift
/// let reader = try AttachmentRangeReader(source: try FileByteSource(url: staged), encryption: encryption)
/// let header = try reader.plaintext(0..<16)
/// ```
package struct AttachmentRangeReader: Sendable {
    /// The ciphertext.
    private let source: any JSONByteSource
    /// The file's key and IV.
    private let keystream: AttachmentKeystream

    /// A reader over `source`, whose SHA-256 must be `encryption`'s; read by chunks of `chunkSize` bytes while it is
    /// checked.
    package init(
        source: any JSONByteSource, encryption: AttachmentEncryption, chunkSize: Int = AttachmentCipher.chunkSize
    ) throws(AttachmentRangeFailure) {
        var digest = SHA256()
        for range in AttachmentCipher.ranges(of: source.byteCount, chunkSize: chunkSize) {
            do {
                digest.update(data: try source.read(range))
            } catch {
                throw .unreadable
            }
        }
        guard ConstantTime.equal(Array(digest.finalize()), encryption.ciphertextSHA256) == .equal else {
            throw .hashMismatch
        }
        self.source = source
        keystream = AttachmentKeystream(key: encryption.key, iv: encryption.iv)
    }

    /// The plaintext length, equal to the ciphertext's (CTR adds nothing).
    package var byteCount: Int { source.byteCount }

    /// The plaintext of `range`, which lies within `0..<byteCount`.
    package func plaintext(_ range: Range<Int>) throws(AttachmentRangeFailure) -> [UInt8] {
        let ciphertext: [UInt8]
        do {
            ciphertext = try source.read(range)
        } catch {
            throw .unreadable
        }
        do {
            return try keystream.apply(ciphertext, at: UInt64(clamping: range.lowerBound))
        } catch {
            throw .cipher
        }
    }
}

extension AttachmentRangeReader {
    /// The first `count` plaintext bytes of `source` (fewer when it is shorter), decrypted without checking the file's
    /// hash: only for telling what kind of file it is (`LocationGate` reads a signature), never for decoding it. A
    /// reader that decodes the file takes `init(source:encryption:)`, which checks the hash first.
    package static func unverifiedHead(
        _ count: Int, of source: any JSONByteSource, encryption: AttachmentEncryption
    ) throws(AttachmentRangeFailure) -> [UInt8] {
        let ciphertext: [UInt8]
        do {
            ciphertext = try source.read(0..<min(count, source.byteCount))
        } catch {
            throw .unreadable
        }
        do {
            return try AttachmentKeystream(key: encryption.key, iv: encryption.iv).apply(ciphertext, at: 0)
        } catch {
            throw .cipher
        }
    }
}

/// Why staged ciphertext could not be read by range.
package enum AttachmentRangeFailure: Error, Sendable, Equatable {
    /// The file could not be read.
    case unreadable
    /// The file's SHA-256 is not the one its staging recorded.
    case hashMismatch
    /// CommonCrypto failed.
    case cipher
}
