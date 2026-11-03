package import FabricCore
package import FabricCrypto
package import FabricJSON
package import Foundation

/// Writes staged ciphertext (ES 1.5.7, DC 12.5): the plaintext streams through EI's `AttachmentEncryptor` with a fresh
/// key and IV straight into `staging/` under a hidden temporary name, which is renamed to 16 random bytes in hexadecimal
/// once complete. No plaintext byte is written to `staging/`, and no name is derived from the content (attack
/// R2-NOTIFICATIONS-17).
///
/// It lives in FabricAPI (CR-W12-60), the lowest target both FabricMedia (the video and audio branch) and FabricSync (the
/// attachment preparation core the interface and the agent share) depend on that may do I/O, so both stage through one
/// writer (Law 18).
///
/// ```swift
/// let staged = try StagingWriter.stage(try FileByteSource(url: chosen), in: paths.account(key).stagingFolder, census: census)
/// ```
package enum StagingWriter {
    /// The `Content-Type` staged ciphertext is uploaded with.
    package static let contentType = "application/octet-stream"

    /// Encrypts `source` into a new staged file under `staging`, reading it by chunks of `AttachmentCipher.chunkSize`;
    /// the chunks and the open file count in `census` (backbone 6.4).
    ///
    /// `staging/` is created when missing, but never the account directory that holds it (`AccountFolder`): that exists
    /// from the store's creation until the logout journal's wipe retires it (backbone 3.1, EI 1.11), and a preparation
    /// that ends after the wipe must not bring it back. A missing account directory fails with `io`.
    package static func stage(_ source: some JSONByteSource, in staging: AccountFolder, census: ResourceCensus)
        throws(StagingFailure) -> StagedCiphertext
    {
        var stream = try StagingStream(in: staging, census: census)
        let size = max(AttachmentCipher.chunkSize, 1)
        for start in stride(from: 0, to: source.byteCount, by: size) {
            let plaintext: [UInt8]
            do {
                plaintext = try source.read(start..<min(start + size, source.byteCount))
            } catch {
                stream.discard()
                throw .unreadable
            }
            try stream.write(plaintext)
        }
        return try stream.finish()
    }
}

/// One staged file being written chunk by chunk: what `StagingWriter` streams a whole source through, and what an
/// image rewrite writes into as ImageIO produces its bytes (the attachment preparation core's encrypting consumer), so
/// a GPS-free rewrite never exists as plaintext on disk (AA 7.7).
///
/// Every failure deletes the partial file before it is thrown; `discard()` deletes it when the writer gives up. One
/// stream has one owner, which finishes or discards it once. Like `AttachmentCipher`'s whole-file pass, it meters each
/// plaintext chunk and the ciphertext made of it in the census's `crypto.attachmentChunks` until the file took them, so
/// the meter's peak is at most two chunks at any file size (backbone 6.4).
package struct StagingStream {
    /// The hidden name the file has until it is complete.
    private let partial: URL
    /// The random name it gets when complete.
    private let final: URL
    /// The open file.
    private var sink: FileAttachmentSink
    /// The cipher, with this file's fresh key and IV.
    private var encryptor: AttachmentEncryptor
    /// Where each chunk is held until the file took it.
    private let held: HeldBytes
    /// The plaintext bytes written so far.
    package private(set) var byteCount: UInt64 = 0

    /// A new stream into `staging`, which is created when missing but never with the account directory; its chunks and
    /// its open file count in `census`.
    package init(in staging: AccountFolder, census: ResourceCensus) throws(StagingFailure) {
        do throws(AccountFolderFailure) {
            try staging.create(.standard)
        } catch {
            switch error {
            case .diskFull: throw .full
            case .accountDirectoryMissing, .refused: throw .io
            }
        }
        do {
            encryptor = try AttachmentEncryptor()
        } catch {
            throw .cipher
        }
        let name = RandomName.make()
        partial = staging.url.appending(path: ".\(name).partial", directoryHint: .notDirectory)
        final = staging.url.appending(path: name, directoryHint: .notDirectory)
        held = census.heldBytes(CensusName("crypto.attachmentChunks"))
        do {
            sink = try FileAttachmentSink.create(at: partial, census: census)
        } catch {
            throw StagingFailure(error)
        }
    }

    /// Encrypts and appends the next plaintext bytes.
    package mutating func write(_ plaintext: [UInt8]) throws(StagingFailure) {
        held.hold(plaintext.count)
        defer { held.release(plaintext.count) }
        let ciphertext: [UInt8]
        do {
            ciphertext = try encryptor.encrypt(plaintext)
        } catch {
            sink.discard()
            throw .cipher
        }
        held.hold(ciphertext.count)
        defer { held.release(ciphertext.count) }
        do {
            try sink.write(ciphertext)
        } catch {
            sink.discard()
            throw StagingFailure(error)
        }
        byteCount = byteCount.addingReportingOverflow(UInt64(plaintext.count)).partialValue
    }

    /// Closes the file and gives it its random name.
    package func finish() throws(StagingFailure) -> StagedCiphertext {
        do {
            try sink.finish()
            try FileManager.default.moveItem(at: partial, to: final)
        } catch let failure as FileWriteFailure {
            try? FileManager.default.removeItem(at: partial)
            throw StagingFailure(failure)
        } catch {
            try? FileManager.default.removeItem(at: partial)
            throw StagingFailure(FileWriteFailure(fileError: error))
        }
        return StagedCiphertext(
            file: StagedFile(url: final, byteCount: byteCount, contentType: StagingWriter.contentType), encryption: encryptor.finish())
    }

    /// Deletes the partial file.
    package mutating func discard() {
        sink.discard()
    }
}

/// A staged file that exists on disk only as `AttachmentCipher` output (EI 1.29).
package struct StagedCiphertext: Sendable, Equatable {
    /// The ciphertext file, named by 16 random bytes: no content address, so a name reveals nothing.
    package let file: StagedFile
    /// Key, IV and ciphertext SHA-256 (`EncryptedFile` without `url`); sealed wherever it is persisted.
    package let encryption: AttachmentEncryption

    /// A staged ciphertext.
    package init(file: StagedFile, encryption: AttachmentEncryption) {
        self.file = file
        self.encryption = encryption
    }

    /// Deletes the file (a preparation that stages it and then fails, before any intent references it).
    package func remove() {
        try? FileManager.default.removeItem(at: file.url)
    }
}

/// Why staging failed (CR-W12-60): FabricMedia maps it into `MediaPreparationFailure`, the attachment preparation core
/// into its own failure.
package enum StagingFailure: Error, Sendable, Equatable {
    /// The attachment cipher failed.
    case cipher
    /// The source could not be read.
    case unreadable
    /// No space left on the volume.
    case full
    /// Another file-system failure, or the account directory is gone.
    case io

    /// The staging failure of a file write failure.
    package init(_ failure: FileWriteFailure) {
        switch failure {
        case .full: self = .full
        case .io: self = .io
        }
    }
}
