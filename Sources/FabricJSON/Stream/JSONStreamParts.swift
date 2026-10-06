/// The parts of one indexed array, each within a `PartBudget` (backbone 2.1 state parts).
///
/// A part holds at most `maxElements` elements and at most `maxBytes` of their bytes; an element larger
/// than `maxBytes` forms a part alone. For a spilled body only one part's bytes are in memory at a time,
/// so a 40,000-member state array is read 2,000 events at a time. Calling `parts(of:)` again starts over,
/// which is how the normaliser first collects a room's non-member state and then yields member parts.
package struct JSONStreamParts {
    /// Where the elements come from.
    private var source: PartSource
    /// The bound of one part.
    private let budget: PartBudget
    /// The index of the next part.
    private var nextIndex = 0

    /// Parts of `source` within `budget`.
    init(source: PartSource, budget: PartBudget) {
        self.source = source
        self.budget = budget
    }

    /// The next part, or `nil` after the last.
    package mutating func next() throws(JSONStreamError) -> JSONStreamPart? {
        let elements: [JSONView]
        switch source {
        case .tape(let remaining):
            guard !remaining.isEmpty else {
                return nil
            }
            let taken = PartCut.prefixLength(remaining.map(\.byteCount), budget: budget)
            elements = Array(remaining.prefix(taken))
            source = .tape(Array(remaining.dropFirst(taken)))
        case .source(var reader):
            guard let part = try reader.nextPart(budget: budget) else {
                return nil
            }
            elements = part
            source = .source(reader)
        }
        defer { nextIndex += 1 }
        return JSONStreamPart(index: nextIndex, elements: elements)
    }
}

/// Where a part sequence reads elements from.
enum PartSource {
    /// The not yet yielded elements of an in-memory array.
    case tape([JSONView])
    /// A streaming reader over the array's range in a source body.
    case source(SourceArrayPartReader)
}

/// The budget rule shared by both sources.
enum PartCut {
    /// How many of the leading elements (given their byte sizes) form the next part; at least one.
    static func prefixLength(_ sizes: [Int], budget: PartBudget) -> Int {
        var bytes = 0
        let fitting = sizes.prefix(budget.maxElements).prefix { size in
            bytes += size
            return bytes <= budget.maxBytes
        }.count
        return max(fitting, 1)
    }
}

/// Reads the elements of one array of a source body part by part.
///
/// A tokenizer streams the array's byte range to find element boundaries without keeping bytes; when a
/// part is complete, its byte range is read once and parsed on its own, so memory holds one part.
struct SourceArrayPartReader {
    /// The body's source.
    private let source: any JSONByteSource
    /// The tokenizer over the array's range, positioned after the last element of the previous part.
    private var tokenizer: JSONTokenizer
    /// An element found while closing the previous part, which starts the next one.
    private var carried: ElementRange?
    /// Whether the closing bracket has been seen.
    private var progress = ArrayProgress.open

    /// Starts reading the array at `range` of `source`.
    init(source: any JSONByteSource, range: Range<Int>) throws(JSONStreamError) {
        self.source = source
        let reader = SourceChunkReader(source: source, range: range)
        var tokenizer = JSONTokenizer(cursor: ByteCursor(source: reader))
        let first: JSONToken
        do {
            first = try tokenizer.next()
        } catch {
            throw .grammar(error)
        }
        guard case .arrayStart = first else {
            throw .bodyChanged
        }
        self.tokenizer = tokenizer
    }

    /// The elements of the next part, or `nil` after the last.
    mutating func nextPart(budget: PartBudget) throws(JSONStreamError) -> [JSONView]? {
        var ranges: [ElementRange] = carried.map { [$0] } ?? []
        carried = nil
        var bytes = ranges.reduce(0) { $0 + $1.count }
        while ranges.count < budget.maxElements, let element = try nextElement() {
            guard ranges.isEmpty || bytes + element.count <= budget.maxBytes else {
                carried = element
                break
            }
            ranges.append(element)
            bytes += element.count
        }
        guard let first = ranges.first, let last = ranges.last else {
            return nil
        }
        let entries = ranges.reduce(1) { $0 + $1.tapeEntries }
        let view = try JSONStreamReader.parse(try Self.bracketed(source, first.start..<last.end), tapeEntries: entries)
        do {
            return try view.elements()
        } catch {
            throw .bodyChanged
        }
    }

    /// The elements at `range` of `source` as one JSON array: `[`, the range, `]`, in a single buffer filled
    /// chunk by chunk.
    ///
    /// Concatenating a whole-range read with the brackets would hold the part's bytes three times (the read,
    /// the copy with `[` and a doubled copy for `]`); filling one buffer of the exact size holds them once
    /// plus one 64 KiB chunk, which keeps a state part within its memory budget (backbone 2.1, DC 17).
    private static func bracketed(_ source: any JSONByteSource, _ range: Range<Int>) throws(JSONStreamError) -> [UInt8] {
        var bytes: [UInt8] = []
        bytes.reserveCapacity(range.count + 2)
        bytes.append(UInt8(ascii: "["))
        var chunks = SourceChunkReader(source: source, range: range)
        while true {
            let chunk: [UInt8]
            do {
                chunk = try chunks.nextChunk()
            } catch {
                throw .grammar(error)
            }
            guard !chunk.isEmpty else {
                break
            }
            bytes.append(contentsOf: chunk)
        }
        bytes.append(UInt8(ascii: "]"))
        return bytes
    }

    /// The byte range of the next element, or `nil` at the closing bracket.
    private mutating func nextElement() throws(JSONStreamError) -> ElementRange? {
        switch progress {
        case .closed:
            return nil
        case .open:
            break
        }
        let baseDepth = tokenizer.depth
        var start: Int?
        var entries = 0
        while true {
            let token: JSONToken
            do {
                token = try tokenizer.next()
            } catch {
                throw .grammar(error)
            }
            switch token {
            case .objectStart(let offset), .arrayStart(let offset):
                entries += 1
                start = start ?? offset
            case .string(let string):
                entries += 1
                guard let open = start else {
                    return ElementRange(start: string.range.start, end: string.range.end, tapeEntries: entries)
                }
                start = open
            case .number(let range), .literal(_, let range):
                entries += 1
                guard let open = start else {
                    return ElementRange(start: range.start, end: range.end, tapeEntries: entries)
                }
                start = open
            case .objectEnd(let end), .arrayEnd(let end):
                guard tokenizer.depth >= baseDepth else {
                    progress = .closed
                    return nil
                }
                if tokenizer.depth == baseDepth, let open = start {
                    return ElementRange(start: open, end: end, tapeEntries: entries)
                }
            case .key:
                entries += 1
            case .end:
                progress = .closed
                return nil
            }
        }
    }
}

/// The byte range of one array element.
struct ElementRange {
    /// The first byte.
    let start: Int
    /// Just past the last byte.
    let end: Int
    /// The tape entries the element parses into (one per value and key), counted while its boundaries were
    /// found, so the part's tape is allocated once at its final size instead of growing by doubling.
    let tapeEntries: Int

    /// The element's byte length.
    var count: Int { end - start }
}

/// Whether an array's closing bracket has been read.
enum ArrayProgress {
    /// Elements may follow.
    case open
    /// The array is complete.
    case closed
}
