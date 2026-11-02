internal import FabricAPI
internal import FabricCore
internal import FabricCrypto
internal import FabricJSON
import Foundation

/// Writes staged ciphertext (ES 1.5.7, DC 12.5): the plaintext streams through EI's `AttachmentCipher` with a
/// fresh key and IV straight into `staging/` under a hidden temporary name, which is renamed to 16 random
/// bytes in hexadecimal once complete. No plaintext byte is written to `staging/`, and no name is derived
/// from the content (attack R2-NOTIFICATIONS-17).
enum StagingWriter {
    /// The `Content-Type` staged ciphertext is uploaded with.
    static let contentType = "application/octet-stream"

    /// Encrypts `source` into a new staged file under `staging`; the cipher's chunks and the open file count in `census`.
    static func stage(_ source: some JSONByteSource, in staging: URL, census: ResourceCensus) throws(MediaPreparationFailure)
        -> StagedCiphertext
    {
        let name = RandomName.make()
        let partial = staging.appending(path: ".\(name).partial", directoryHint: .notDirectory)
        let final = staging.appending(path: name, directoryHint: .notDirectory)
        do {
            try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        } catch {
            throw .storage(MediaStorageFailure(fileError: error))
        }
        var sink: FileAttachmentSink
        do {
            sink = try FileAttachmentSink.create(at: partial, census: census)
        } catch {
            throw .storage(error)
        }
        let encryption: AttachmentEncryption
        do {
            encryption = try AttachmentCipher.encrypt(source: source, into: &sink, census: census)
            try sink.finish()
            try FileManager.default.moveItem(at: partial, to: final)
        } catch let failure as AttachmentStreamError<MediaStorageFailure> {
            throw Self.failure(of: failure)
        } catch let failure as MediaStorageFailure {
            try? FileManager.default.removeItem(at: partial)
            throw .storage(failure)
        } catch {
            try? FileManager.default.removeItem(at: partial)
            throw .storage(MediaStorageFailure(fileError: error))
        }
        return StagedCiphertext(
            file: StagedFile(url: final, byteCount: UInt64(clamping: source.byteCount), contentType: contentType), encryption: encryption)
    }

    /// The preparation failure of a stream failure (the cipher discarded its output already).
    private static func failure(of error: AttachmentStreamError<MediaStorageFailure>) -> MediaPreparationFailure {
        switch error {
        case .cipher: .cipher
        case .sink(let failure): .storage(failure)
        case .source: .unreadable
        }
    }
}
