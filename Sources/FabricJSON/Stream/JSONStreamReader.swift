/// Reads a large JSON body in two passes with bounded memory (backbone 2.1, 2.2; DC 6.4).
///
/// Pass 1 (`init`) validates the whole grammar and indexes the byte ranges of every top-level section,
/// every member of the fan-out object and every array at a partition path; nothing is applied before the
/// whole body is known to parse. Pass 2 reads one indexed value at a time: `items()` yields every head
/// section before any member, whatever their order in the bytes (tuwunel writes `rooms` before
/// `to_device` and `account_data`, attack R2-PERFORMANCE-10), and `parts(of:)` yields an oversized array
/// in parts within the layout's `PartBudget`. A source body is read in 64 KiB chunks and only the value
/// being yielded is materialised; an in-memory body is parsed into one tape and indexed the same way.
///
/// ```swift
/// let reader = try JSONStreamReader(body: .source(try FileByteSource(url: spill)), layout: .syncResponse)
/// var items = reader.items()
/// while let item = try items.next() { ... }
/// ```
package struct JSONStreamReader: Sendable {
    /// The layout the body was indexed with.
    package let layout: JSONStreamLayout
    /// Top-level sections other than the fan-out object, in byte order.
    package let sections: [IndexedSection]
    /// Members of the fan-out object's groups, in byte order.
    package let members: [IndexedMember]
    /// Where values are read from.
    private let source: StreamSource

    /// Pass 1: validates and indexes `body`.
    package init(body: JSONBody, layout: JSONStreamLayout) throws(JSONStreamError) {
        self.layout = layout
        let index: StreamIndexResult
        switch body {
        case .memory(let bytes):
            let document: JSONDocument
            do {
                document = try JSONDocument.parse(bytes)
            } catch {
                throw .grammar(error)
            }
            index = try TapeStreamIndexer.index(document, layout: layout)
            source = .tape(document)
        case .source(let bytes):
            index = try SourceStreamIndexer.index(bytes, layout: layout)
            source = .source(bytes)
        }
        sections = index.sections
        members = index.members
    }

    /// Pass 2 in head-first order: every section, then every member.
    package func items() -> JSONStreamItems {
        JSONStreamItems(reader: self)
    }

    /// The value of one section.
    package func view(of section: IndexedSection) throws(JSONStreamError) -> JSONView {
        switch (source, section.anchor) {
        case (.tape(let document), .tape(let index)):
            return JSONView(document: document, index: index)
        case (.source(let bytes), _):
            return try Self.parse(try Self.read(bytes, section.range))
        case (.tape, .source):
            throw .bodyChanged
        }
    }

    /// The value of one member with its partitioned arrays replaced by `[]`.
    package func view(of member: IndexedMember) throws(JSONStreamError) -> JSONView {
        let elided = Self.outermost(member.partitions.map(\.range))
        switch (source, member.anchor) {
        case (.tape(let document), .tape(let index)):
            guard !elided.isEmpty else {
                return JSONView(document: document, index: index)
            }
            return try Self.parse(try Self.splice(member.range, eliding: elided) { range throws(JSONStreamError) in Array(document.bytes[range]) })
        case (.source(let bytes), _):
            return try Self.parse(try Self.splice(member.range, eliding: elided) { range throws(JSONStreamError) in try Self.read(bytes, range) })
        case (.tape, .source):
            throw .bodyChanged
        }
    }

    /// The parts of a partitioned (or inline) array, each within the layout's part budget.
    package func parts(of array: IndexedArray) throws(JSONStreamError) -> JSONStreamParts {
        switch (source, array.anchor) {
        case (.tape(let document), .tape(let index)):
            let elements: [JSONView]
            do {
                elements = try JSONView(document: document, index: index).elements()
            } catch {
                throw .bodyChanged
            }
            return JSONStreamParts(source: .tape(elements), budget: layout.partBudget)
        case (.source(let bytes), _):
            return JSONStreamParts(
                source: .source(try SourceArrayPartReader(source: bytes, range: array.range)), budget: layout.partBudget)
        case (.tape, .source):
            throw .bodyChanged
        }
    }

    /// Reads a byte range of the source.
    static func read(_ source: any JSONByteSource, _ range: Range<Int>) throws(JSONStreamError) -> [UInt8] {
        do {
            return try SourceChunkReader.read(source, range)
        } catch {
            throw .grammar(error)
        }
    }

    /// Parses bytes that pass 1 already validated.
    static func parse(_ bytes: [UInt8]) throws(JSONStreamError) -> JSONView {
        do {
            return try JSONDocument.parse(bytes).root
        } catch {
            throw .bodyChanged
        }
    }

    /// Parses bytes that pass 1 already validated into a tape reserved for `tapeEntries` entries.
    static func parse(_ bytes: [UInt8], tapeEntries: Int) throws(JSONStreamError) -> JSONView {
        do {
            return try JSONDocument.parse(bytes, tapeEntries: tapeEntries).root
        } catch {
            throw .bodyChanged
        }
    }

    /// The bytes of `range` with every range in `elided` replaced by `[]`.
    private static func splice(
        _ range: Range<Int>, eliding elided: [Range<Int>], read: (Range<Int>) throws(JSONStreamError) -> [UInt8]
    ) throws(JSONStreamError) -> [UInt8] {
        let boundaries = [range.lowerBound] + elided.flatMap { [$0.lowerBound, $0.upperBound] } + [range.upperBound]
        let pieces = stride(from: 0, to: boundaries.count, by: 2).map { boundaries[$0]..<boundaries[$0 + 1] }
        var bytes: [UInt8] = []
        for (offset, piece) in pieces.enumerated() {
            if offset > 0 {
                bytes.append(contentsOf: "[]".utf8)
            }
            bytes.append(contentsOf: try read(piece))
        }
        return bytes
    }

    /// The ranges not contained in another range, sorted.
    private static func outermost(_ ranges: [Range<Int>]) -> [Range<Int>] {
        ranges.sorted { $0.lowerBound < $1.lowerBound }.reduce(into: []) { kept, range in
            if let last = kept.last, last.upperBound >= range.upperBound {
                return
            }
            kept.append(range)
        }
    }
}

/// Pass 2 in head-first order.
package struct JSONStreamItems {
    /// The reader whose values are read.
    private let reader: JSONStreamReader
    /// The sections not yet yielded.
    private var sections: IndexingIterator<[IndexedSection]>
    /// The members not yet yielded; read only after the last section.
    private var members: IndexingIterator<[IndexedMember]>

    /// Starts at the first section.
    init(reader: JSONStreamReader) {
        self.reader = reader
        sections = reader.sections.makeIterator()
        members = reader.members.makeIterator()
    }

    /// The next item, or `nil` after the last member.
    package mutating func next() throws(JSONStreamError) -> JSONStreamItem? {
        if let section = sections.next() {
            return .section(section, try reader.view(of: section))
        }
        guard let member = members.next() else {
            return nil
        }
        return .member(member, try reader.view(of: member))
    }
}

/// Where a reader's values come from.
private enum StreamSource: Sendable {
    /// An in-memory body parsed into one tape.
    case tape(JSONDocument)
    /// A body read by range.
    case source(any JSONByteSource)
}
