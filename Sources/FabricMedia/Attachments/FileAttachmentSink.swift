internal import FabricCore
internal import FabricCrypto
internal import FabricJSON
import Foundation

/// An `AttachmentSink` that appends to a file it created; `discard()` closes and deletes it, so output the
/// decryptor or the cipher refused never stays on disk (EI 1.29).
///
/// Used for decrypted plaintext in the temporary area (`AttachmentReader`), for staged ciphertext
/// (`MediaPreparer`) and for the plain bytes of an import into the cache.
struct FileAttachmentSink: AttachmentSink {
    /// The file.
    let url: URL
    /// The open handle.
    private let handle: FileHandle
    /// Counts the handle in the census's `files.open` (backbone 6.4) until the sink's last copy goes.
    private let open: LiveToken

    /// A sink over the existing, empty file at `url`, counted in `census`.
    init(url: URL, census: ResourceCensus = .standalone()) throws(MediaStorageFailure) {
        do {
            handle = try FileHandle(forWritingTo: url)
        } catch {
            throw MediaStorageFailure(fileError: error)
        }
        self.url = url
        open = census.counter(CensusName("files.open")).token()
    }

    /// A sink over a new file at `url` with mode `0600`, counted in `census`.
    static func create(at url: URL, census: ResourceCensus = .standalone()) throws(MediaStorageFailure) -> FileAttachmentSink {
        guard FileManager.default.createFile(atPath: url.path(percentEncoded: false), contents: nil, attributes: [.posixPermissions: 0o600])
        else {
            throw .probe(url.deletingLastPathComponent())
        }
        return try FileAttachmentSink(url: url, census: census)
    }

    /// Appends bytes.
    mutating func write(_ bytes: [UInt8]) throws(MediaStorageFailure) {
        do {
            try handle.write(contentsOf: bytes)
        } catch {
            throw MediaStorageFailure(fileError: error)
        }
    }

    /// Closes and deletes the file.
    mutating func discard() {
        try? handle.close()
        try? FileManager.default.removeItem(at: url)
    }

    /// Flushes and closes the file, keeping it.
    func finish() throws(MediaStorageFailure) {
        do {
            try handle.synchronize()
            try handle.close()
        } catch {
            throw MediaStorageFailure(fileError: error)
        }
    }
}

/// Bytes in memory read by range, for the attachment cipher (`JSONByteSource` is FabricJSON's name for any
/// source read by range).
struct MemoryByteSource: JSONByteSource {
    /// The bytes.
    let data: Data

    /// The number of bytes.
    var byteCount: Int { data.count }

    /// Exactly the bytes of `range`.
    func read(_ range: Range<Int>) throws(JSONByteSourceError) -> [UInt8] {
        guard range.lowerBound >= 0, range.upperBound <= data.count else {
            throw .unreadable(offset: range.lowerBound)
        }
        return Array(data[data.startIndex.advanced(by: range.lowerBound)..<data.startIndex.advanced(by: range.upperBound)])
    }
}
