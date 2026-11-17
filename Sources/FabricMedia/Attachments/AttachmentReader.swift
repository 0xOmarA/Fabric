internal import CryptoKit
internal import FabricAPI
package import FabricCore
package import FabricCrypto
internal import FabricJSON
package import Foundation

/// Turns cached bytes into something a decoder or another framework may read (ES 1.5.6).
///
/// Plain media is decoded from its cache file; a plain file another framework opens (a viewer, Quick Look, a save) gets
/// a hard link of the cache file in the temporary area (a copy when the two are on different volumes), so the cache's
/// size eviction can delete its own name while the viewer or the save still reads the bytes. Encrypted media is
/// decrypted with EI's streaming
/// `AttachmentDecryptor` (EI 1.29), which hashes the ciphertext as it goes; the plaintext is used only after
/// `finish()` reports `.hashMatches`, and a mismatch discards whatever was written. Images up to 16 MiB are
/// decrypted into memory for decoding; everything else goes to a `0600` file in the temporary area, deleted
/// when its consumer closes it. Memory is one chunk for any size (MEM-05).
///
/// ```swift
/// let plaintext = try await AttachmentReader.plaintext(of: cached, use: .decodeImage, area: .current)
/// defer { plaintext.close() }
/// ```
package enum AttachmentReader {
    /// Decrypted images up to this size stay in memory.
    package static let memoryLimit = 16 << 20

    /// The plaintext of `media` for `use`. A hash mismatch is `.hashMismatch` with no plaintext left anywhere.
    @concurrent
    package static func plaintext(
        of media: CachedMedia, use: PlaintextUse, area: TemporaryPlaintextArea, census: ResourceCensus = .standalone()
    ) async throws(MediaFailure) -> Plaintext {
        guard case .encrypted(let file) = media.key.source else {
            switch use {
            case .decodeImage:
                return .cacheFile(media.file.url)
            case .openFile:
                do {
                    return .temporary(try area.link(media.file.url))
                } catch {
                    throw .storage(error)
                }
            }
        }
        let source: FileByteSource
        do {
            source = try FileByteSource(url: media.file.url)
        } catch {
            throw .storage(.io)
        }
        switch use {
        case .decodeImage where source.byteCount <= memoryLimit:
            return .memory(try decryptToMemory(source, encryption: file.encryption, census: census))
        case .decodeImage, .openFile:
            return .temporary(try decryptToFile(source, encryption: file.encryption, area: area, census: census))
        }
    }

    /// Whether the ciphertext at `url` has the SHA-256 the event declared, read in 1 MiB chunks; run on every
    /// encrypted download before it is cached, so a corrupted or substituted file fails before any plaintext
    /// exists (C61).
    @concurrent
    package static func check(ciphertext url: URL, against encryption: AttachmentEncryption) async throws(MediaFailure)
        -> CiphertextCheck
    {
        let source: FileByteSource
        do {
            source = try FileByteSource(url: url)
        } catch {
            throw .storage(.io)
        }
        var digest = SHA256()
        for start in stride(from: 0, to: source.byteCount, by: AttachmentCipher.chunkSize) {
            do {
                digest.update(data: try source.read(start..<min(start + AttachmentCipher.chunkSize, source.byteCount)))
            } catch {
                throw .storage(.io)
            }
        }
        return Array(digest.finalize()) == encryption.ciphertextSHA256 ? .matches : .mismatch
    }

    /// Decrypts into memory.
    private static func decryptToMemory(
        _ source: FileByteSource, encryption: AttachmentEncryption, census: ResourceCensus
    ) throws(MediaFailure) -> Data {
        let verdict: AttachmentVerdict<MemoryAttachmentSink>
        do {
            verdict = try AttachmentCipher.decrypt(source: source, encryption: encryption, into: MemoryAttachmentSink(), census: census)
        } catch {
            throw failure(of: error)
        }
        switch verdict {
        case .hashMatches(let sink): return Data(sink.bytes)
        case .hashMismatch: throw .hashMismatch
        }
    }

    /// Decrypts into a new temporary file.
    private static func decryptToFile(
        _ source: FileByteSource, encryption: AttachmentEncryption, area: TemporaryPlaintextArea, census: ResourceCensus
    ) throws(MediaFailure) -> TemporaryPlaintext {
        let file: TemporaryPlaintext
        let sink: FileAttachmentSink
        do {
            file = try area.create()
        } catch {
            throw .storage(error)
        }
        do {
            sink = try FileAttachmentSink(url: file.url, census: census)
        } catch {
            file.close()
            throw .storage(MediaStorageFailure(error))
        }
        let verdict: AttachmentVerdict<FileAttachmentSink>
        do {
            verdict = try AttachmentCipher.decrypt(source: source, encryption: encryption, into: sink, census: census)
        } catch {
            file.close()
            throw failure(of: error)
        }
        switch verdict {
        case .hashMatches(let finished):
            do {
                try finished.finish()
            } catch {
                file.close()
                throw .storage(MediaStorageFailure(error))
            }
            return file
        case .hashMismatch:
            file.close()
            throw .hashMismatch
        }
    }

    /// The media failure of a stream failure.
    private static func failure<SinkFailure>(of error: AttachmentStreamError<SinkFailure>) -> MediaFailure {
        switch error {
        case .cipher: .decryptionFailed(.cipher)
        case .sink(let failure as FileWriteFailure): .storage(MediaStorageFailure(failure))
        case .sink: .storage(.io)
        case .source: .storage(.io)
        }
    }
}

/// What the plaintext is for.
package enum PlaintextUse: Sendable, Hashable {
    /// ImageIO decoding; small encrypted images stay in memory.
    case decodeImage
    /// Another framework opens a file: AVFoundation, Quick Look, Open With, saving.
    case openFile
}

/// Readable plaintext of a cached resource.
package enum Plaintext: Sendable, Hashable {
    /// Decrypted bytes in memory.
    case memory(Data)
    /// The cache file of plain media, read by a decode.
    case cacheFile(URL)
    /// A decrypted file in the temporary area; `close()` deletes it.
    case temporary(TemporaryPlaintext)

    /// The input for `ImageDecoder`.
    package var imageInput: ImageInput {
        switch self {
        case .memory(let data): .data(data)
        case .cacheFile(let url): .file(url)
        case .temporary(let file): .file(file.url)
        }
    }

    /// Releases the plaintext: deletes a temporary file; nothing for the others.
    package func close() {
        switch self {
        case .memory, .cacheFile: break
        case .temporary(let file): file.close()
        }
    }
}

/// The result of comparing a ciphertext's hash with the event's.
package enum CiphertextCheck: Sendable, Hashable {
    /// The hashes are equal.
    case matches
    /// The file is corrupted or substituted.
    case mismatch
}
