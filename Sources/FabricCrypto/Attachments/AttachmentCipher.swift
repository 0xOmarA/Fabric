internal import FabricCore
package import FabricJSON

/// Whole-file drivers of the attachment streams: read a source by ranges of `chunkSize` bytes and run every
/// chunk through `AttachmentEncryptor` or `AttachmentDecryptor` into a sink (EI 1.29, ES 5.2).
///
/// The source is any `JSONByteSource` (despite the name, FabricJSON's protocol for bytes read by range),
/// including a file on disk. Each chunk goes to the sink before the next is read.
///
/// ```swift
/// var staged = StagingFileSink(...)
/// let encryption = try AttachmentCipher.encrypt(source: try FileByteSource(url: chosen), into: &staged)
/// ```
package enum AttachmentCipher {
    /// The read size: 1 MiB, the chunk ES's transfers use.
    package static let chunkSize = 1 << 20

    /// Encrypts the whole source into `sink` with a fresh key and IV; on any failure the sink's output is
    /// discarded before the error is thrown.
    package static func encrypt<Sink: AttachmentSink>(
        source: some JSONByteSource, into sink: inout Sink, chunkSize: Int = AttachmentCipher.chunkSize
    ) throws(AttachmentStreamError<Sink.Failure>) -> AttachmentEncryption {
        var generator = SystemRandomNumberGenerator()
        return try encrypt(source: source, into: &sink, chunkSize: chunkSize, using: &generator)
    }

    /// Encrypts with a key and IV drawn from `generator`.
    package static func encrypt<Sink: AttachmentSink>(
        source: some JSONByteSource, into sink: inout Sink, chunkSize: Int = AttachmentCipher.chunkSize,
        using generator: inout some RandomNumberGenerator
    ) throws(AttachmentStreamError<Sink.Failure>) -> AttachmentEncryption {
        var encryptor: AttachmentEncryptor
        do {
            encryptor = try AttachmentEncryptor(using: &generator)
        } catch {
            throw .cipher(error)
        }
        for range in ranges(of: source.byteCount, chunkSize: chunkSize) {
            let plaintext: [UInt8]
            do {
                plaintext = try source.read(range)
            } catch {
                sink.discard()
                throw .source(error)
            }
            let ciphertext: [UInt8]
            do {
                ciphertext = try encryptor.encrypt(plaintext)
            } catch {
                sink.discard()
                throw .cipher(error)
            }
            do {
                try sink.write(ciphertext)
            } catch {
                sink.discard()
                throw .sink(error)
            }
        }
        return encryptor.finish()
    }

    /// Decrypts the whole source into `sink` and checks the hash; a failed read discards the sink's output
    /// before the error is thrown, and a hash mismatch discards it inside `finish()`.
    package static func decrypt<Sink: AttachmentSink>(
        source: some JSONByteSource, encryption: AttachmentEncryption, into sink: Sink,
        chunkSize: Int = AttachmentCipher.chunkSize
    ) throws(AttachmentStreamError<Sink.Failure>) -> AttachmentVerdict<Sink> {
        var decryptor = AttachmentDecryptor(encryption: encryption, sink: sink)
        for range in ranges(of: source.byteCount, chunkSize: chunkSize) {
            let chunk: [UInt8]
            do {
                chunk = try source.read(range)
            } catch {
                decryptor.abandon()
                throw .source(error)
            }
            do {
                try decryptor.decrypt(chunk)
            } catch {
                decryptor.abandon()
                throw error
            }
        }
        return decryptor.finish()
    }

    /// Consecutive ranges of at most `chunkSize` bytes covering `0..<byteCount`. Internal rather than private so a test
    /// can plan the ranges of a file of more than 2^32 bytes without reading one (`AttachmentKeystreamLargeOffsetTests`).
    static func ranges(of byteCount: Int, chunkSize: Int) -> some Sequence<Range<Int>> {
        let size = max(chunkSize, 1)
        return stride(from: 0, to: byteCount, by: size).lazy.map { start in
            start..<(start + min(size, byteCount - start))
        }
    }
}
