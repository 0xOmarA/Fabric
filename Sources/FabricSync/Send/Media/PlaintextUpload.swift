internal import FabricAPI
internal import FabricCore
internal import FabricCrypto
internal import FabricWork
internal import Foundation

/// The temporary plaintext of an upload into a room confirmed unencrypted (DC 12.5 `decryptForUpload`): the staged
/// ciphertext streamed through `AttachmentDecryptor` into a 0600 file under `TMPDIR/Fabric-<pid>/` with a random
/// name, used only after the ciphertext hash matched, and deleted when the upload step ends; the launch sweep
/// removes a file a kill left behind.
///
/// The decryption runs at the start of the upload step rather than in a step of its own, so no plaintext ever
/// outlives the request that needs it and no write transaction streams a file; an upload repeated after a crash
/// decrypts again. Nothing is ever written into `staging/` or the media cache (attack R2-NOTIFICATIONS-17).
///
/// ```swift
/// let plaintext = try PlaintextUpload.decrypt(staged, from: staging, into: temporary, census: context.census)
/// defer { plaintext.remove() }
/// try await transfers.upload(..., file: plaintext.file)
/// ```
struct PlaintextUpload: Sendable {
    /// The decrypted file as an upload source, with the plaintext's MIME type.
    let file: StagedFile

    /// Decrypts `staged` into a new temporary file, counting the open file and the chunks held in `census`; a staged
    /// file that is missing or whose hash does not match is a permanent failure of the send.
    static func decrypt(
        _ staged: StagedUpload, from staging: URL, into root: TemporaryPlaintextRoot, census: ResourceCensus
    ) throws(RemoteFailure) -> PlaintextUpload {
        let folder = root.processFolder
        let target = folder.appending(path: UUID().uuidString, directoryHint: .notDirectory)
        let source: FileByteSource
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            source = try FileByteSource(url: staged.url(in: staging))
        } catch {
            throw .classified(.permanent)
        }
        let sink: PlaintextFileSink
        do {
            sink = try PlaintextFileSink(url: target, census: census)
        } catch {
            throw .classified(.storageTransient)
        }
        let verdict: AttachmentVerdict<PlaintextFileSink>
        do {
            verdict = try AttachmentCipher.decrypt(source: source, encryption: staged.encryption, into: sink, census: census)
        } catch {
            try? FileManager.default.removeItem(at: target)
            throw .classified(.storageTransient)
        }
        guard case .hashMatches(let finished) = verdict else {
            throw .classified(.permanent)
        }
        finished.close()
        return PlaintextUpload(file: StagedFile(url: target, byteCount: UInt64(clamping: staged.size), contentType: staged.mimeType))
    }

    /// Deletes the temporary plaintext.
    func remove() {
        try? FileManager.default.removeItem(at: file.url)
    }
}

/// A file sink for decrypted bytes, created 0600; `discard()` deletes it.
struct PlaintextFileSink: AttachmentSink {
    /// The file.
    let url: URL
    /// The open handle.
    private let handle: FileHandle
    /// Counts the handle in the census's `files.open` (backbone 6.4) until the sink's last copy goes.
    private let open: LiveToken

    /// Creates the file with owner-only permissions and opens it, counted in `census`.
    init(url: URL, census: ResourceCensus) throws(PlaintextSinkFailure) {
        guard FileManager.default.createFile(atPath: url.path(percentEncoded: false), contents: nil, attributes: [.posixPermissions: 0o600]) else {
            throw .unwritable
        }
        do {
            handle = try FileHandle(forWritingTo: url)
        } catch {
            try? FileManager.default.removeItem(at: url)
            throw .unwritable
        }
        self.url = url
        open = census.counter(CensusName("files.open")).token()
    }

    /// Appends bytes.
    mutating func write(_ bytes: [UInt8]) throws(PlaintextSinkFailure) {
        do {
            try handle.write(contentsOf: bytes)
        } catch {
            throw .unwritable
        }
    }

    /// Closes and deletes the file.
    mutating func discard() {
        try? handle.close()
        try? FileManager.default.removeItem(at: url)
    }

    /// Closes the finished file.
    func close() {
        try? handle.close()
    }
}

/// Why the temporary plaintext could not be written.
enum PlaintextSinkFailure: Error, Sendable, Equatable {
    /// The file could not be created or written.
    case unwritable
}
