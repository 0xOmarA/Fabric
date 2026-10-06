package import FabricJSON
package import Foundation

/// A file read by byte range: the spilled response bodies of `staging/spill/` (backbone 2.1) as a
/// `JSONByteSource` for `JSONStreamReader`.
///
/// Every read opens the file, seeks and reads inside its own autorelease pool, so concurrent readers
/// never share a file position and `FileHandle`'s autoreleased buffers never pile up across the chunks of
/// a 50 MB body. A long range is read in 64 KiB pieces, so its bytes are held once, not once per buffer. A missing or shortened file is `unreadable`; every reader of a spill file treats that as
/// "not fetched yet" and fetches again (backbone 2.1).
///
/// ```swift
/// let reader = try JSONStreamReader(body: .source(try FileByteSource(url: paths.spillFile(.sync))), layout: .syncResponse)
/// ```
package struct FileByteSource: JSONByteSource {
    /// The file.
    package let url: URL
    /// The file's size when the source was created.
    package let byteCount: Int
    /// The most bytes one `FileHandle` read returns. Each read is a `Data` copied into the result, so a
    /// whole-range read would hold the range twice; 64 KiB chunks keep that second copy small (a state part
    /// of 2 MiB stays one copy plus a chunk, backbone 2.1).
    private static let readChunk = 64 * 1024

    /// A source over the file at `url`, sized now.
    package init(url: URL) throws(FileByteSourceError) {
        let attributes: [FileAttributeKey: Any]
        do {
            attributes = try FileManager.default.attributesOfItem(atPath: url.path(percentEncoded: false))
        } catch {
            throw .missing
        }
        guard let size = (attributes[.size] as? NSNumber)?.intValue else {
            throw .missing
        }
        self.url = url
        byteCount = size
    }

    /// Exactly the bytes of `range`.
    package func read(_ range: Range<Int>) throws(JSONByteSourceError) -> [UInt8] {
        let outcome = autoreleasepool { () -> RangeRead in
            do {
                let handle = try FileHandle(forReadingFrom: url)
                defer { try? handle.close() }
                try handle.seek(toOffset: UInt64(range.lowerBound))
                var bytes: [UInt8] = []
                bytes.reserveCapacity(range.count)
                while bytes.count < range.count {
                    let count = min(range.count - bytes.count, Self.readChunk)
                    guard let data = try handle.read(upToCount: count), !data.isEmpty else {
                        return .short(bytes.count)
                    }
                    bytes.append(contentsOf: data)
                }
                return .complete(bytes)
            } catch {
                return .short(0)
            }
        }
        switch outcome {
        case .complete(let bytes): return bytes
        case .short(let read): throw .unreadable(offset: range.lowerBound + read)
        }
    }
}

/// The outcome of one range read inside an autorelease pool.
private enum RangeRead {
    /// Every byte of the range.
    case complete([UInt8])
    /// The file ended or failed after this many bytes.
    case short(Int)
}

/// Why a file source could not be created.
package enum FileByteSourceError: Error, Sendable, Equatable {
    /// The file does not exist or cannot be inspected.
    case missing
}
