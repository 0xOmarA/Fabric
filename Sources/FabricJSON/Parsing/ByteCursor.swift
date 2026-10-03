/// A forward-only reader of bytes that the tokenizer pulls from, either a whole buffer or a range of a
/// `JSONByteSource`.
///
/// The tape parser reads an in-memory buffer as one chunk; the stream reader reads a spilled body in fixed
/// chunks of `SourceChunkReader.chunkSize`, so its memory stays bounded by one chunk whatever the body size
/// (backbone 2.1). Offsets are absolute positions in the underlying buffer or source.
struct ByteCursor {
    /// The bytes currently available.
    private var chunk: [UInt8]
    /// The next unread position inside `chunk`.
    private var position: Int
    /// The absolute offset of `chunk[0]`.
    private var chunkStart: Int
    /// Where further chunks come from.
    private var supply: ChunkSupply

    /// A cursor over a complete in-memory buffer.
    init(bytes: [UInt8]) {
        chunk = bytes
        position = 0
        chunkStart = 0
        supply = .exhausted
    }

    /// A cursor over a byte range of a source, read in chunks.
    init(source: SourceChunkReader) {
        chunk = []
        position = 0
        chunkStart = source.nextOffset
        supply = .source(source)
    }

    /// The absolute offset of the next unread byte.
    var offset: Int { chunkStart + position }

    /// The next byte without consuming it, or `nil` when the input is exhausted.
    mutating func peek() throws(JSONParseError) -> UInt8? {
        if position < chunk.count {
            return chunk[position]
        }
        return try refill() ? chunk[position] : nil
    }

    /// Consumes the byte that `peek()` returned.
    mutating func advance() {
        position += 1
    }

    /// Loads the next chunk; reports whether any byte became available.
    private mutating func refill() throws(JSONParseError) -> Bool {
        switch supply {
        case .exhausted:
            return false
        case .source(var reader):
            let next = try reader.nextChunk()
            chunkStart += chunk.count
            chunk = next
            position = 0
            supply = next.isEmpty ? .exhausted : .source(reader)
            return !next.isEmpty
        }
    }
}

/// Where a cursor gets more bytes.
private enum ChunkSupply {
    /// No more bytes exist beyond the current chunk.
    case exhausted
    /// More chunks are read from a source.
    case source(SourceChunkReader)
}

/// Reads one byte range of a `JSONByteSource` in fixed-size chunks.
struct SourceChunkReader {
    /// Bytes read per chunk: large enough to amortise reads, small enough to keep memory flat.
    static let chunkSize = 64 * 1024

    /// The source.
    private let source: any JSONByteSource
    /// The absolute offset of the next chunk.
    private(set) var nextOffset: Int
    /// The offset just past the range.
    private let limit: Int

    /// Reads `range` of `source`.
    init(source: any JSONByteSource, range: Range<Int>) {
        self.source = source
        nextOffset = range.lowerBound
        limit = range.upperBound
    }

    /// The next chunk of the range; empty once the range is consumed.
    mutating func nextChunk() throws(JSONParseError) -> [UInt8] {
        let end = min(nextOffset + Self.chunkSize, limit)
        guard end > nextOffset else {
            return []
        }
        let bytes = try Self.read(source, nextOffset..<end)
        nextOffset = end
        return bytes
    }

    /// Reads exactly `range` of `source`, as a grammar-level failure when the source cannot.
    static func read(_ source: any JSONByteSource, _ range: Range<Int>) throws(JSONParseError) -> [UInt8] {
        let bytes: [UInt8]
        do {
            bytes = try source.read(range)
        } catch {
            switch error {
            case .unreadable(let offset): throw .unreadable(offset: offset)
            }
        }
        guard bytes.count == range.count else {
            throw .unreadable(offset: range.lowerBound + bytes.count)
        }
        return bytes
    }
}
