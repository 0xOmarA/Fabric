internal import CryptoKit
internal import FabricCore
package import FabricJSON

/// Streaming encryption of one attachment (spec "Sending encrypted attachments"; EI 1.29, ES 1.5.7).
///
/// A fresh key and a fresh IV whose low 64 bits are zero, AES-256-CTR with the spec's 64-bit counter, and
/// SHA-256 over the ciphertext as it is produced. Chunks may have any size; memory is one chunk. ES's
/// `MediaPreparer` feeds the source file through it straight into a staged ciphertext file, so no plaintext
/// copy of an outgoing file is ever written.
///
/// ```swift
/// var encryptor = try AttachmentEncryptor()
/// try sink.write(try encryptor.encrypt(chunk))   // for every chunk
/// let encryption = encryptor.finish()
/// ```
package struct AttachmentEncryptor: Sendable {
    /// The key and IV of this file.
    private let keystream: AttachmentKeystream
    /// SHA-256 over the ciphertext so far.
    private var digest = SHA256()
    /// The plaintext bytes encrypted so far.
    private var offset: UInt64 = 0

    /// An encryptor with key and IV from the system CSPRNG.
    package init() throws(AttachmentCipherError) {
        var generator = SystemRandomNumberGenerator()
        try self.init(using: &generator)
    }

    /// An encryptor with key and IV drawn from `generator`: 32 key bytes, then 8 IV bytes followed by 8 zero
    /// counter bytes. It throws only if the 16 IV bytes were refused as a block, which cannot happen.
    package init(using generator: inout some RandomNumberGenerator) throws(AttachmentCipherError) {
        let key = AttachmentKey(using: &generator)
        do {
            let iv = try AESBlock(RandomBytes.bytes(count: 8, using: &generator) + Array(repeating: 0, count: 8))
            keystream = AttachmentKeystream(key: key, iv: iv)
        } catch {
            throw .cipher(error)
        }
    }

    /// Encrypts the next chunk of the file.
    package mutating func encrypt(_ chunk: [UInt8]) throws(AttachmentCipherError) -> [UInt8] {
        let ciphertext = try keystream.apply(chunk, at: offset)
        offset = try AttachmentKeystream.advance(offset, by: chunk.count)
        digest.update(data: ciphertext)
        return ciphertext
    }

    /// The key, IV and ciphertext hash for the event content.
    package func finish() -> AttachmentEncryption {
        AttachmentEncryption(key: keystream.key, iv: keystream.iv, ciphertextSHA256: Array(digest.finalize()))
    }
}

/// Streaming decryption of one attachment into a sink (EI 1.29, ES 1.5.6, DC 12.5).
///
/// The ciphertext is hashed as it goes and the plaintext written to the sink, which is a staging area:
/// nothing may use the plaintext until `finish()` returns `.hashMatches`. On a mismatch `finish()` calls the
/// sink's `discard()` (the staging file is deleted) and returns `.hashMismatch`, which callers report as
/// `mediaTampered`.
///
/// ```swift
/// var decryptor = AttachmentDecryptor(encryption: encryption, sink: stagingFile)
/// try decryptor.decrypt(chunk)                  // for every ciphertext chunk
/// switch decryptor.finish() { case .hashMatches(let file): ...; case .hashMismatch: ... }
/// ```
package struct AttachmentDecryptor<Sink: AttachmentSink> {
    /// The key and IV of the file.
    private let keystream: AttachmentKeystream
    /// The hash the ciphertext must have.
    private let expectedSHA256: [UInt8]
    /// SHA-256 over the ciphertext so far.
    private var digest = SHA256()
    /// The ciphertext bytes decrypted so far.
    private var offset: UInt64 = 0
    /// Where the plaintext goes.
    private var sink: Sink
    /// Where each plaintext chunk is metered until the sink took it (backbone 6.4).
    private let held: ChunkMetering

    /// A decryptor for a received or staged file.
    package init(encryption: AttachmentEncryption, sink: Sink) {
        self.init(encryption: encryption, sink: sink, metering: .unmetered)
    }

    /// A decryptor whose plaintext chunks are held in `held` until the sink took them: `AttachmentCipher.decrypt`'s.
    init(encryption: AttachmentEncryption, sink: Sink, held: HeldBytes) {
        self.init(encryption: encryption, sink: sink, metering: .metered(held))
    }

    /// A decryptor metering its plaintext as `metering` says.
    private init(encryption: AttachmentEncryption, sink: Sink, metering: ChunkMetering) {
        keystream = AttachmentKeystream(key: encryption.key, iv: encryption.iv)
        expectedSHA256 = encryption.ciphertextSHA256
        self.sink = sink
        held = metering
    }

    /// Decrypts the next ciphertext chunk into the sink.
    package mutating func decrypt(_ chunk: [UInt8]) throws(AttachmentStreamError<Sink.Failure>) {
        digest.update(data: chunk)
        let plaintext: [UInt8]
        do {
            plaintext = try keystream.apply(chunk, at: offset)
            offset = try AttachmentKeystream.advance(offset, by: chunk.count)
        } catch {
            throw .cipher(error)
        }
        held.hold(plaintext.count)
        defer { held.release(plaintext.count) }
        do {
            try sink.write(plaintext)
        } catch {
            throw .sink(error)
        }
    }

    /// Discards what was written when the stream cannot be completed (a failed read or write).
    package mutating func abandon() {
        sink.discard()
    }

    /// Compares the ciphertext hash; on a mismatch the sink's output is discarded first.
    package consuming func finish() -> AttachmentVerdict<Sink> {
        guard ConstantTime.equal(Array(digest.finalize()), expectedSHA256) == .equal else {
            sink.discard()
            return .hashMismatch
        }
        return .hashMatches(sink)
    }
}

/// Where a decryptor meters the plaintext chunk it holds (backbone 6.4).
private enum ChunkMetering: Sendable {
    /// Nowhere: a decryptor driven chunk by chunk by its caller, which meters its own buffers.
    case unmetered
    /// In this meter.
    case metered(HeldBytes)

    /// `bytes` are held.
    func hold(_ bytes: Int) {
        if case .metered(let meter) = self {
            meter.hold(bytes)
        }
    }

    /// `bytes` are no longer held.
    func release(_ bytes: Int) {
        if case .metered(let meter) = self {
            meter.release(bytes)
        }
    }
}

/// Where a stream's output goes: a staging file (FabricMedia), memory, or a test double.
///
/// FabricCrypto does no I/O, so the file sinks live with their owners. `discard()` is the promise that
/// output which must not be used (a hash mismatch, a failed source) is removed.
package protocol AttachmentSink {
    /// Why a write failed.
    associatedtype Failure: Error

    /// Appends bytes.
    mutating func write(_ bytes: [UInt8]) throws(Failure)
    /// Removes everything written; the sink is unusable afterwards.
    mutating func discard()
}

/// A sink that collects the output in memory (images up to 16 MiB are decrypted into memory, ES 1.5.6).
package struct MemoryAttachmentSink: AttachmentSink, Sendable {
    /// The bytes written so far.
    package private(set) var bytes: [UInt8] = []

    /// An empty sink.
    package init() {}

    /// Appends bytes.
    package mutating func write(_ bytes: [UInt8]) {
        self.bytes.append(contentsOf: bytes)
    }

    /// Overwrites and drops what was written.
    package mutating func discard() {
        bytes.replaceSubrange(bytes.indices, with: repeatElement(0, count: bytes.count))
        bytes = []
    }
}

/// The result of a finished decryption.
package enum AttachmentVerdict<Sink> {
    /// The ciphertext had the expected hash; the sink holds the complete, authentic plaintext.
    case hashMatches(Sink)
    /// The ciphertext was altered or is another file; the sink's output was discarded.
    case hashMismatch
}

/// The spec's AES-CTR keystream of one attachment: the IV's first 64 bits fixed, its last 64 bits a
/// counter that wraps within those 64 bits.
///
/// The wrap is what the spec's "64-bit counter prefixed by a 64-bit IV" means and what nio and WebCrypto's
/// `length: 64` do; it differs from a 128-bit counter only for a received IV whose counter half starts near
/// 2^64, which `attachmentsInteropBothDirections` covers. CommonCrypto's CTR increments exactly the low 64
/// bits, so each chunk is one call from the counter block of its offset.
struct AttachmentKeystream: Sendable {
    /// The file's key.
    let key: AttachmentKey
    /// The initial counter block.
    let iv: AESBlock

    /// XORs `input` with the keystream starting `offset` bytes into the file.
    func apply(_ input: [UInt8], at offset: UInt64) throws(AttachmentCipherError) -> [UInt8] {
        let skip = Int(offset % UInt64(AESBlock.length))
        let block = iv.low64 &+ offset / UInt64(AESBlock.length)
        let counter = Array(iv.bytes.prefix(8)) + (0..<8).reversed().map { UInt8(truncatingIfNeeded: block >> (8 * UInt64($0))) }
        do {
            let output = try key.secret.withSecretBytes { keyBytes throws(CipherError) in
                try CommonCryptoShim.ctr(key: keyBytes, counter: counter, input: Array(repeating: 0, count: skip) + input)
            }
            return Array(output.dropFirst(skip))
        } catch {
            throw .cipher(error)
        }
    }

    /// The offset after `count` more bytes; a file of 2^64 bytes or more is refused.
    static func advance(_ offset: UInt64, by count: Int) throws(AttachmentCipherError) -> UInt64 {
        let next = offset.addingReportingOverflow(UInt64(count))
        guard !next.overflow else {
            throw .streamTooLong
        }
        return next.partialValue
    }
}

/// Why an attachment cipher step failed.
package enum AttachmentCipherError: Error, Sendable, Equatable {
    /// CommonCrypto failed.
    case cipher(CipherError)
    /// The stream passed 2^64 bytes.
    case streamTooLong
}

/// Why a streamed decryption or encryption stopped.
package enum AttachmentStreamError<SinkFailure: Error>: Error {
    /// The cipher failed.
    case cipher(AttachmentCipherError)
    /// The sink refused a write.
    case sink(SinkFailure)
    /// The source could not deliver a range.
    case source(JSONByteSourceError)
}
