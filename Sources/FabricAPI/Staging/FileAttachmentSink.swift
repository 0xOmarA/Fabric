package import FabricCore
package import FabricCrypto
package import FabricJSON
package import Foundation

/// An `AttachmentSink` that appends to a file it created; `discard()` closes and deletes it, so output the decryptor or
/// the cipher refused never stays on disk (EI 1.29).
///
/// It lives in FabricAPI (CR-W12-60) because both FabricMedia (decrypted plaintext in the temporary area, the plain
/// bytes of an import into the cache, the video branch's staging) and FabricSync (the attachment preparation core) write
/// through it, and FabricMedia cannot reach FabricSync (G1).
package struct FileAttachmentSink: AttachmentSink {
    /// The file.
    package let url: URL
    /// The open handle.
    private let handle: FileHandle
    /// Counts the handle in the census's `files.open` (backbone 6.4) until the sink's last copy goes.
    private let open: LiveToken

    /// A sink over the existing, empty file at `url`, counted in `census`.
    package init(url: URL, census: ResourceCensus = .standalone()) throws(FileWriteFailure) {
        do {
            handle = try FileHandle(forWritingTo: url)
        } catch {
            throw FileWriteFailure(fileError: error)
        }
        self.url = url
        open = census.counter(CensusName("files.open")).token()
    }

    /// A sink over a new file at `url` with mode `0600`, counted in `census`.
    package static func create(at url: URL, census: ResourceCensus = .standalone()) throws(FileWriteFailure) -> FileAttachmentSink {
        guard FileManager.default.createFile(atPath: url.path(percentEncoded: false), contents: nil, attributes: [.posixPermissions: 0o600])
        else {
            throw .probe(url.deletingLastPathComponent())
        }
        return try FileAttachmentSink(url: url, census: census)
    }

    /// Appends bytes.
    package mutating func write(_ bytes: [UInt8]) throws(FileWriteFailure) {
        do {
            try handle.write(contentsOf: bytes)
        } catch {
            throw FileWriteFailure(fileError: error)
        }
    }

    /// Closes and deletes the file.
    package mutating func discard() {
        try? handle.close()
        try? FileManager.default.removeItem(at: url)
    }

    /// Flushes and closes the file, keeping it.
    package func finish() throws(FileWriteFailure) {
        do {
            try handle.synchronize()
            try handle.close()
        } catch {
            throw FileWriteFailure(fileError: error)
        }
    }
}

/// How a file write failed: the only distinction a caller acts on is a full disk (it tells the user to free space)
/// against any other failure.
package enum FileWriteFailure: Error, Sendable, Hashable {
    /// No space left on the volume.
    case full
    /// Another file-system failure.
    case io

    /// Free space below which a failed write that carries no error of its own is reported as a full disk.
    package static let fullThreshold = 8 << 20

    /// The class of a file-system error: no space left, or another failure.
    package init(fileError: any Error) {
        let posix = (fileError as NSError).underlyingErrors.compactMap { $0 as? POSIXError }.first ?? (fileError as? POSIXError)
        let cocoa = (fileError as? CocoaError)?.code
        self = posix?.code == .ENOSPC || cocoa == .fileWriteOutOfSpace ? .full : .io
    }

    /// Classifies a failed write in `directory` that carries no error of its own (a file that could not be created) by
    /// the free space of its volume: `.full` below `fullThreshold`, else `.io`. The nearest existing ancestor answers
    /// for a folder that does not exist yet.
    package static func probe(_ directory: URL) -> FileWriteFailure {
        let existing = sequence(first: directory.standardizedFileURL) { url in
            let parent = url.deletingLastPathComponent()
            return parent.path == url.path ? nil : parent
        }.first { FileManager.default.fileExists(atPath: $0.path(percentEncoded: false)) }
        guard let existing, let free = try? existing.resourceValues(forKeys: [.volumeAvailableCapacityKey]).volumeAvailableCapacity
        else {
            return .io
        }
        return free < fullThreshold ? .full : .io
    }
}

/// Bytes in memory read by range, for the attachment cipher (`JSONByteSource` is FabricJSON's name for any source read
/// by range): a thumbnail rendered in memory is staged through it.
package struct MemoryByteSource: JSONByteSource {
    /// The bytes.
    package let data: Data

    /// Bytes to read.
    package init(data: Data) {
        self.data = data
    }

    /// The number of bytes.
    package var byteCount: Int { data.count }

    /// Exactly the bytes of `range`.
    package func read(_ range: Range<Int>) throws(JSONByteSourceError) -> [UInt8] {
        guard range.lowerBound >= 0, range.upperBound <= data.count else {
            throw .unreadable(offset: range.lowerBound)
        }
        return Array(data[data.startIndex.advanced(by: range.lowerBound)..<data.startIndex.advanced(by: range.upperBound)])
    }
}
