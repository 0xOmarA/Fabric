package import FabricJSON
package import Foundation

/// Whether a file about to be sent still says where it was made (ES 1.5.7): the check of the staged bytes after a
/// picture was rewritten and before it is uploaded. It reads the bytes itself, never through ImageIO, the library that
/// wrote them, and it is conservative: metadata it cannot read is reported as `unreadableMetadata`, so a caller treats
/// "cannot tell" as "not clean".
///
/// What it looks at, in every file whatever its type:
/// - every TIFF structure anywhere in the bytes (an EXIF block in a JPEG, PNG, WebP, HEIF or TIFF, an embedded preview's
///   own EXIF): a GPS IFD with any field but its version, IPTC-IIM in tag 33723, and a maker note other than Apple's
///   (whose format is known to hold no location; another maker's may name a city); a TIFF file must also reference
///   every one of its bytes, so metadata a copy unlinked but left behind is not missed;
/// - every XML name in the bytes (XMP in any container, also inside JSON): a qualified name whose local part
///   `LocationNames` calls a location;
/// - every Photoshop image resource 0x0404: IPTC-IIM city, sublocation, region, country and location datasets;
/// - XMP written as UTF-16, which the name scan cannot read.
///
/// And by container: a PNG's text chunks are inflated and hexadecimal raw profiles decoded, then checked the same way,
/// and a chunk outside the known list is unreadable; a JPEG's extended XMP is reassembled before it is checked; in HEIF
/// and AVIF a compressed or fragmented metadata item is unreadable; a JPEG XL Brotli box is unreadable.
///
/// ```swift
/// let traces = LocationCheck.traces(in: try FileByteSource(url: staged))
/// guard traces.isEmpty else { ... }
/// ```
package enum LocationCheck {
    /// Every trace of a location in `source`; empty when it carries none.
    package static func traces(in source: some JSONByteSource) -> Set<LocationTrace> {
        var scan = LocationScan(source: source, depth: 0)
        scan.run()
        return scan.traces
    }

    /// Every trace of a location in `data`.
    package static func traces(in data: Data) -> Set<LocationTrace> {
        traces(in: MemoryByteSource(data: data))
    }
}

/// One trace of a location, named by where it was found (logged publicly: it holds no content of the file).
package enum LocationTrace: Sendable, Hashable, CustomStringConvertible {
    /// A GPS IFD with a position in an EXIF block.
    case exifGPS
    /// An XMP property naming coordinates or a place.
    case xmp(LocationKind)
    /// An IPTC-IIM dataset naming a place.
    case iptcPlace
    /// A maker note of a format that may hold a place.
    case makerNote
    /// A video's or a recording's location: QuickTime `©xyz`, 3GPP `loci` or a `location` metadata key.
    case movieLocation
    /// Metadata the check cannot read, so cannot clear.
    case unreadableMetadata(UnreadableMetadata)

    /// The trace for a log line.
    package var description: String {
        switch self {
        case .exifGPS: "EXIF GPS"
        case .xmp(let kind): "XMP \(kind.rawValue)"
        case .iptcPlace: "IPTC place"
        case .makerNote: "maker note"
        case .movieLocation: "movie location"
        case .unreadableMetadata(let what): "unreadable \(what.rawValue)"
        }
    }
}

extension LocationTrace {
    /// Whether the trace is a location found, rather than metadata the check could not read.
    package var isFound: Bool {
        if case .unreadableMetadata = self {
            return false
        }
        return true
    }
}

/// Metadata the check could not read.
package enum UnreadableMetadata: String, Sendable, Hashable {
    /// The file could not be read.
    case file
    /// A PNG text chunk that does not inflate.
    case pngText
    /// A PNG chunk outside the known list.
    case pngChunk
    /// A JPEG's extended XMP that does not reassemble.
    case jpegExtendedXMP
    /// A compressed or fragmented HEIF metadata item.
    case heifItem
    /// A JPEG XL Brotli-compressed box.
    case brotliBox
    /// XMP in UTF-16.
    case utf16XMP
    /// More TIFF headers than any picture has.
    case tiffHeaders
    /// Bytes of a TIFF file that nothing in it references (metadata a copy unlinked but left).
    case tiffUnreferenced
    /// A video or audio file in a container the check does not read, or whose structure does not parse.
    case mediaContainer
    /// A timed metadata track in a format other than Apple's, or a track of another kind the check does not read.
    case movieTrack
    /// A track of words the person sees: text, chapters, subtitles or captions.
    case textTrack
    /// ID3 tags in a movie file.
    case id3
}

/// One run of the check over one source.
private struct LocationScan {
    /// The bytes.
    let source: any JSONByteSource
    /// How deep inside other metadata these bytes are (inflated text, decoded profiles).
    let depth: Int
    /// What was found.
    var traces: Set<LocationTrace> = []
    /// Where TIFF headers start.
    private var tiffHeaders: [Int] = []
    /// Where Photoshop resources 0x0404 start.
    private var resources: [Int] = []

    /// The sweep's window size.
    private static let window = 1 << 20
    /// The bytes read around a window, so a name across its edge is seen whole.
    private static let margin = 256
    /// More TIFF headers than this is not a picture's metadata.
    private static let maximumHeaders = 4_096

    /// A scan of `source`.
    init(source: some JSONByteSource, depth: Int) {
        self.source = source
        self.depth = depth
    }

    /// Runs every part of the check.
    mutating func run() {
        sweep()
        for header in tiffHeaders {
            TIFFWalk(scan: self, base: header).walk(into: &traces, wholeFile: header == 0)
        }
        for resource in resources {
            if let iim = resourceData(at: resource) {
                traces.formUnion(IIM.places(in: iim))
            }
        }
        guard let head = read(0..<min(16, source.byteCount)) else {
            return
        }
        if head.starts(with: [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) {
            checkPNG()
        } else if head.starts(with: [0xFF, 0xD8]) {
            checkJPEGExtendedXMP()
        } else if head.count >= 8, head[4..<8].elementsEqual("ftyp".utf8) || head[4..<8].elementsEqual("JXL ".utf8) {
            ISOBoxes(scan: self).check(into: &traces)
        }
    }

    // MARK: Reading

    /// The bytes of `range` clamped to the file, or nil (recorded) when they cannot be read.
    func read(_ range: Range<Int>) -> [UInt8]? {
        let clamped = max(0, range.lowerBound)..<min(max(range.upperBound, 0), source.byteCount)
        guard !clamped.isEmpty else {
            return []
        }
        return try? source.read(clamped)
    }

    /// A big-endian or little-endian unsigned number of `count` bytes at `offset`, or nil past the end.
    func number(at offset: Int, _ count: Int, little: Bool) -> Int? {
        guard offset >= 0, offset + count <= source.byteCount, let bytes = read(offset..<offset + count), bytes.count == count else {
            return nil
        }
        return (little ? bytes.reversed() : bytes).reduce(0) { $0 << 8 | Int($1) }
    }

    // MARK: The sweep

    /// Reads the whole file window by window, noting TIFF headers and Photoshop resources and judging XML names.
    private mutating func sweep() {
        var start = 0
        while start < source.byteCount {
            let end = min(start + Self.window, source.byteCount)
            let from = max(0, start - Self.margin)
            guard let window = read(from..<min(end + Self.margin, source.byteCount)) else {
                traces.insert(.unreadableMetadata(.file))
                return
            }
            sweep(window, from: from, checking: (start - from)..<(end - from))
            start = end
        }
        if tiffHeaders.count > Self.maximumHeaders {
            traces.insert(.unreadableMetadata(.tiffHeaders))
            tiffHeaders.removeAll()
        }
    }

    /// Judges the positions `checking` of `window`, which starts at file offset `from`.
    private mutating func sweep(_ window: [UInt8], from: Int, checking: Range<Int>) {
        func at(_ index: Int) -> UInt8 {
            index >= 0 && index < window.count ? window[index] : 0
        }
        for index in checking {
            switch window[index] {
            case 0x49 where at(index + 1) == 0x49 && at(index + 2) == 0x2A && at(index + 3) == 0,
                0x4D where at(index + 1) == 0x4D && at(index + 2) == 0 && at(index + 3) == 0x2A:
                if tiffHeaders.count <= Self.maximumHeaders {
                    tiffHeaders.append(from + index)
                }
            case 0x38 where at(index + 1) == 0x42 && at(index + 2) == 0x49 && at(index + 3) == 0x4D && at(index + 4) == 0x04
                && at(index + 5) == 0x04:
                resources.append(from + index)
            case 0x3A:
                if let kind = XMLName.qualified(in: window, colon: index) {
                    traces.insert(.xmp(kind))
                }
            case 0x3C:
                if let kind = XMLName.unqualified(in: window, bracket: index) {
                    traces.insert(.xmp(kind))
                }
            case 0x78 where at(index + 1) == 0 && at(index + 2) == 0x6D && at(index + 3) == 0 && at(index + 4) == 0x70 && at(index + 5) == 0
                && at(index + 6) == 0x6D && at(index + 7) == 0 && at(index + 8) == 0x65:
                traces.insert(.unreadableMetadata(.utf16XMP))
            default:
                continue
            }
        }
    }

    /// The IPTC-IIM of the Photoshop resource 0x0404 at `offset`: its Pascal name padded to an even length, then a
    /// four-byte size.
    private func resourceData(at offset: Int) -> [UInt8]? {
        guard let nameLength = number(at: offset + 6, 1, little: false) else {
            return nil
        }
        let sizeAt = offset + 6 + (nameLength + 2) / 2 * 2
        guard let size = number(at: sizeAt, 4, little: false), size > 0 else {
            return nil
        }
        return read(sizeAt + 4..<sizeAt + 4 + min(size, 1 << 20))
    }

    /// Checks `bytes` found inside this file's metadata as a file of their own.
    private mutating func checkNested(_ bytes: [UInt8]) {
        guard depth < 3 else {
            traces.insert(.unreadableMetadata(.pngText))
            return
        }
        var nested = LocationScan(source: MemoryByteSource(data: Data(bytes)), depth: depth + 1)
        nested.run()
        traces.formUnion(nested.traces)
    }

    // MARK: PNG

    /// The PNG chunks a picture may carry; anything else may hold metadata in a form the check does not know.
    private static let pngChunks: Set<String> = [
        "IHDR", "PLTE", "IDAT", "IEND", "tRNS", "cHRM", "gAMA", "iCCP", "sBIT", "sRGB", "cICP", "mDCV", "cLLI", "bKGD", "hIST", "pHYs",
        "sPLT", "tIME", "eXIf", "tEXt", "zTXt", "iTXt", "acTL", "fcTL", "fdAT", "iDOT", "oFFs", "pCAL", "sCAL", "sTER",
    ]

    /// Walks a PNG's chunks: text is inflated and checked, unknown chunks are unreadable.
    private mutating func checkPNG() {
        var offset = 8
        while offset + 12 <= source.byteCount {
            guard let length = number(at: offset, 4, little: false), let kindBytes = read(offset + 4..<offset + 8) else {
                traces.insert(.unreadableMetadata(.pngChunk))
                return
            }
            let kind = String(decoding: kindBytes, as: UTF8.self)
            let body = offset + 8
            offset = body + length + 4
            guard Self.pngChunks.contains(kind) else {
                traces.insert(.unreadableMetadata(.pngChunk))
                continue
            }
            guard ["tEXt", "zTXt", "iTXt"].contains(kind), let data = read(body..<body + min(length, 64 << 20)) else {
                continue
            }
            checkPNGText(kind, data)
        }
    }

    /// Checks one PNG text chunk's text, inflated when compressed and hex-decoded when it is a raw profile.
    private mutating func checkPNGText(_ kind: String, _ data: [UInt8]) {
        guard let keywordEnd = data.firstIndex(of: 0) else {
            return
        }
        let keyword = String(decoding: data[..<keywordEnd], as: UTF8.self)
        let text: [UInt8]?
        switch kind {
        case "zTXt":
            text = Inflate.zlib(Array(data[min(keywordEnd + 2, data.count)...]))
        case "iTXt":
            var cursor = keywordEnd + 3
            for _ in 0..<2 {
                cursor = (data[min(cursor, data.count)...].firstIndex(of: 0) ?? data.count) + 1
            }
            let rest = Array(data[min(cursor, data.count)...])
            text = data.count > keywordEnd + 1 && data[keywordEnd + 1] == 1 ? Inflate.zlib(rest) : rest
        default:
            text = Array(data[min(keywordEnd + 1, data.count)...])
        }
        guard let text else {
            traces.insert(.unreadableMetadata(.pngText))
            return
        }
        if kind != "tEXt" {
            checkNested(text)
        }
        if keyword.hasPrefix("Raw profile type") {
            checkNested(Hex.profile(text))
        }
    }

    // MARK: JPEG

    /// Reassembles a JPEG's extended XMP (APP1 segments of `http://ns.adobe.com/xmp/extension/`, in pieces at stated
    /// offsets) and checks it whole, since a property name may be cut between two segments.
    private mutating func checkJPEGExtendedXMP() {
        let signature = Array("http://ns.adobe.com/xmp/extension/\0".utf8)
        var pieces: [String: (total: Int, parts: [(Int, [UInt8])])] = [:]
        var offset = 2
        while offset + 4 <= source.byteCount {
            guard number(at: offset, 1, little: false) == 0xFF, let marker = number(at: offset + 1, 1, little: false) else {
                break
            }
            if marker == 0xFF {
                offset += 1
                continue
            }
            if marker == 0xD8 || marker == 0x01 || (0xD0...0xD7).contains(marker) {
                offset += 2
                continue
            }
            guard marker != 0xDA, marker != 0xD9, let length = number(at: offset + 2, 2, little: false), length >= 2 else {
                break
            }
            if marker == 0xE1, let body = read(offset + 4..<offset + 2 + length), body.starts(with: signature),
                body.count >= signature.count + 40
            {
                let guid = String(decoding: body[signature.count..<signature.count + 32], as: UTF8.self)
                let total = body[(signature.count + 32)..<(signature.count + 36)].reduce(0) { $0 << 8 | Int($1) }
                let at = body[(signature.count + 36)..<(signature.count + 40)].reduce(0) { $0 << 8 | Int($1) }
                pieces[guid, default: (total, [])].parts.append((at, Array(body[(signature.count + 40)...])))
            }
            offset += 2 + length
        }
        for (_, xmp) in pieces {
            guard xmp.total <= 64 << 20 else {
                traces.insert(.unreadableMetadata(.jpegExtendedXMP))
                continue
            }
            var whole = [UInt8](repeating: 0x20, count: xmp.total)
            for (at, part) in xmp.parts {
                guard at >= 0, at + part.count <= whole.count else {
                    traces.insert(.unreadableMetadata(.jpegExtendedXMP))
                    continue
                }
                whole.replaceSubrange(at..<at + part.count, with: part)
            }
            checkNested(whole)
        }
    }
}

/// XML names in raw bytes, judged by `LocationNames`.
private enum XMLName {
    /// Whether `byte` may be part of an XML name (ASCII subset).
    static func isNameByte(_ byte: UInt8) -> Bool {
        (0x41...0x5A).contains(byte) || (0x61...0x7A).contains(byte) || (0x30...0x39).contains(byte) || byte == 0x5F || byte == 0x2D
            || byte == 0x2E
    }

    /// Bytes that may come before an element or attribute name.
    static let before: Set<UInt8> = [0x20, 0x09, 0x0A, 0x0D, 0x3C, 0x2F, 0x22, 0x27, 0x7B, 0x2C, 0x28]
    /// Bytes that may end an element or attribute name.
    static let after: Set<UInt8> = [0x3D, 0x3E, 0x2F, 0x20, 0x09, 0x0A, 0x0D, 0x22, 0x27]

    /// The location kind of the qualified name `prefix:local` whose colon is at `colon`, when it is one.
    static func qualified(in bytes: [UInt8], colon: Int) -> LocationKind? {
        var start = colon
        while start > 0, colon - start < 32, isNameByte(bytes[start - 1]) {
            start -= 1
        }
        guard start < colon, start == 0 || before.contains(bytes[start - 1]) else {
            return nil
        }
        guard let local = local(in: bytes, from: colon + 1) else {
            return nil
        }
        return LocationNames.kind(of: local)
    }

    /// The location kind of an unqualified element name after `<` at `bracket`: only a place's exact name, or a
    /// coordinate name of eight characters or more, so pixel data rarely matches by chance.
    static func unqualified(in bytes: [UInt8], bracket: Int) -> LocationKind? {
        guard let local = local(in: bytes, from: bracket + 1), let kind = LocationNames.kind(of: local) else {
            return nil
        }
        return kind == .place || local.count >= 8 ? kind : nil
    }

    /// The name starting at `start` when a name-ending byte follows it.
    private static func local(in bytes: [UInt8], from start: Int) -> String? {
        var end = start
        while end < bytes.count, end - start < 64, isNameByte(bytes[end]) {
            end += 1
        }
        guard end > start, end < bytes.count, after.contains(bytes[end]) else {
            return nil
        }
        return String(decoding: bytes[start..<end], as: UTF8.self)
    }
}

/// IPTC-IIM datasets.
private enum IIM {
    /// The record 2 datasets that name a place: content location code and name, city, sublocation, province or state,
    /// country code and name.
    static let placeDatasets: Set<UInt8> = [26, 27, 90, 92, 95, 100, 101]

    /// A trace for every non-empty place dataset of `bytes`.
    static func places(in bytes: [UInt8]) -> Set<LocationTrace> {
        var offset = 0
        while offset + 5 <= bytes.count, bytes[offset] == 0x1C {
            let record = bytes[offset + 1]
            let dataset = bytes[offset + 2]
            var length = Int(bytes[offset + 3]) << 8 | Int(bytes[offset + 4])
            var header = 5
            if length & 0x8000 != 0 {
                let count = length & 0x7FFF
                guard count <= 4, offset + 5 + count <= bytes.count else {
                    return [.unreadableMetadata(.file)]
                }
                length = bytes[(offset + 5)..<(offset + 5 + count)].reduce(0) { $0 << 8 | Int($1) }
                header += count
            }
            if record == 2, placeDatasets.contains(dataset), length > 0 {
                return [.iptcPlace]
            }
            offset += header + length
        }
        return []
    }
}

/// One TIFF structure in a file: its IFD chain, Exif, interoperability and sub-IFDs, and what they say.
private struct TIFFWalk {
    /// The scan whose bytes it reads.
    let scan: LocationScan
    /// Where the header starts; offsets are from here.
    let base: Int
    /// Whether numbers are little-endian.
    let little: Bool

    /// A walk of the TIFF structure at `base`.
    init(scan: LocationScan, base: Int) {
        self.scan = scan
        self.base = base
        little = scan.number(at: base, 1, little: false) == 0x49
    }

    /// One IFD entry.
    struct Entry {
        /// The tag.
        let tag: Int
        /// The field type.
        let type: Int
        /// The value count.
        let count: Int
        /// The value's offset from the base, or the inline value's position.
        let valueAt: Int
    }

    /// The byte size of one value of `type`, or nil when the type is not TIFF's.
    static func size(of type: Int) -> Int? {
        switch type {
        case 1, 2, 6, 7: 1
        case 3, 8: 2
        case 4, 9, 11, 13: 4
        case 5, 10, 12: 8
        default: nil
        }
    }

    /// The entries of the IFD at `offset`, or nil when it is not one (noise that looked like a header).
    func entries(at offset: Int) -> [Entry]? {
        let at = base + offset
        guard offset >= 8, let count = scan.number(at: at, 2, little: little), (1...1_000).contains(count) else {
            return nil
        }
        var entries: [Entry] = []
        for index in 0..<count {
            let entry = at + 2 + index * 12
            guard let tag = scan.number(at: entry, 2, little: little), let type = scan.number(at: entry + 2, 2, little: little),
                let size = Self.size(of: type), let valueCount = scan.number(at: entry + 4, 4, little: little),
                let value = scan.number(at: entry + 8, 4, little: little)
            else {
                return nil
            }
            entries.append(Entry(tag: tag, type: type, count: valueCount, valueAt: size * valueCount <= 4 ? entry + 8 - base : value))
        }
        return entries
    }

    /// Which IFD an offset was reached as.
    enum Directory {
        /// An image, Exif or interoperability IFD.
        case ordinary
        /// The GPS IFD.
        case gps
    }

    /// Records what the structure's IFDs say about a location. When the structure is the whole file (a TIFF picture),
    /// every byte must be referenced by an IFD, a value or the image data: a copy that unlinks old metadata but leaves its
    /// bytes in the file (ImageIO's lossless TIFF copy does) is reported as unreadable.
    func walk(into traces: inout Set<LocationTrace>, wholeFile: Bool) {
        guard let first = scan.number(at: base + 4, 4, little: little) else {
            return
        }
        var pending: [(Int, Directory)] = [(first, .ordinary)]
        var seen: Set<Int> = []
        var covered: [Range<Int>] = [0..<8]
        while let next = pending.popLast(), seen.count < 64 {
            let (offset, directory) = next
            guard offset != 0, seen.insert(offset).inserted, let entries = entries(at: offset) else {
                continue
            }
            covered.append(offset..<offset + 2 + entries.count * 12 + 4)
            for entry in entries {
                let length = entry.count * (Self.size(of: entry.type) ?? 1)
                if length > 4 {
                    covered.append(entry.valueAt..<entry.valueAt + length)
                }
            }
            if directory == .gps {
                if entries.contains(where: { $0.tag != 0 }) {
                    traces.insert(.exifGPS)
                }
                continue
            }
            for entry in entries {
                switch entry.tag {
                case 0x8825:
                    if let gps = scan.number(at: base + entry.valueAt, 4, little: little) {
                        pending.append((gps, .gps))
                    }
                case 0x8769, 0xA005, 0x014A:
                    pending += values(of: entry, limit: 64).map { ($0, Directory.ordinary) }
                case 0x927C where entry.count > 0:
                    let head = scan.read(base + entry.valueAt..<base + entry.valueAt + min(entry.count, 10)) ?? []
                    if !head.elementsEqual("Apple iOS\0".utf8) {
                        traces.insert(.makerNote)
                    }
                case 0x83BB:
                    let length = entry.count * (Self.size(of: entry.type) ?? 1)
                    traces.formUnion(IIM.places(in: scan.read(base + entry.valueAt..<base + entry.valueAt + min(length, 1 << 20)) ?? []))
                default:
                    continue
                }
            }
            for (offsets, counts) in [(0x0111, 0x0117), (0x0144, 0x0145), (0x0201, 0x0202)] {
                guard let start = entries.first(where: { $0.tag == offsets }), let size = entries.first(where: { $0.tag == counts }) else {
                    continue
                }
                for (at, count) in zip(values(of: start, limit: 1 << 20), values(of: size, limit: 1 << 20)) {
                    covered.append(at..<at + count)
                }
            }
            if let next = scan.number(at: base + offset + 2 + entries.count * 12, 4, little: little) {
                pending.append((next, .ordinary))
            }
        }
        if wholeFile, Self.unreferenced(covered, total: scan.source.byteCount) {
            traces.insert(.unreadableMetadata(.tiffUnreferenced))
        }
    }

    /// The SHORT or LONG values of `entry`, at most `limit` of them.
    func values(of entry: Entry, limit: Int) -> [Int] {
        let width = entry.type == 3 ? 2 : 4
        guard entry.type == 3 || entry.type == 4 || entry.type == 13 else {
            return []
        }
        return (0..<min(entry.count, limit)).compactMap { scan.number(at: base + entry.valueAt + $0 * width, width, little: little) }
    }

    /// Whether `ranges` leave more than word-alignment padding of `0..<total` unreferenced.
    static func unreferenced(_ ranges: [Range<Int>], total: Int) -> Bool {
        var reached = 0
        for range in ranges.sorted(by: { $0.lowerBound < $1.lowerBound }) {
            if range.lowerBound - reached > 3 {
                return true
            }
            reached = max(reached, range.upperBound)
        }
        return total - reached > 3
    }
}

/// The boxes of an ISO base media file (HEIF, AVIF) or a JPEG XL container: metadata items that are compressed or
/// stored in pieces, and Brotli boxes, which the sweep cannot read.
private struct ISOBoxes {
    /// The scan whose bytes it reads.
    let scan: LocationScan

    /// One box.
    struct Box {
        /// Its four-letter type.
        let type: String
        /// Where its content starts.
        let content: Int
        /// Where it ends.
        let end: Int
    }

    /// The boxes between `start` and `end`.
    func boxes(from start: Int, to end: Int) -> [Box] {
        var boxes: [Box] = []
        var offset = start
        while offset + 8 <= end, boxes.count < 10_000 {
            guard var size = scan.number(at: offset, 4, little: false), let type = scan.read(offset + 4..<offset + 8) else {
                break
            }
            var header = 8
            if size == 1, let large = scan.number(at: offset + 8, 8, little: false) {
                size = large
                header = 16
            } else if size == 0 {
                size = end - offset
            }
            guard size >= header, offset + size <= end else {
                break
            }
            boxes.append(Box(type: String(decoding: type, as: UTF8.self), content: offset + header, end: offset + size))
            offset += size
        }
        return boxes
    }

    /// Records unreadable metadata items and boxes.
    func check(into traces: inout Set<LocationTrace>) {
        let top = boxes(from: 0, to: scan.source.byteCount)
        if top.contains(where: { $0.type == "brob" }) {
            traces.insert(.unreadableMetadata(.brotliBox))
        }
        for meta in top where meta.type == "meta" {
            let children = boxes(from: meta.content + 4, to: meta.end)
            var metadataItems: Set<Int> = []
            for info in children where info.type == "iinf" {
                guard let version = scan.number(at: info.content, 1, little: false) else {
                    continue
                }
                let first = info.content + 4 + (version == 0 ? 2 : 4)
                for entry in boxes(from: first, to: info.end) where entry.type == "infe" {
                    switch item(entry) {
                    case .metadata(let id): metadataItems.insert(id)
                    case .compressed: traces.insert(.unreadableMetadata(.heifItem))
                    case .other: continue
                    }
                }
            }
            for location in children where location.type == "iloc" {
                if fragmented(location, items: metadataItems) {
                    traces.insert(.unreadableMetadata(.heifItem))
                }
            }
        }
    }

    /// What an item info entry describes.
    enum Item {
        /// An Exif or XMP item, by id.
        case metadata(Int)
        /// A compressed XMP item.
        case compressed
        /// Anything else.
        case other
    }

    /// The item an `infe` box (version 2 or 3) describes.
    func item(_ entry: Box) -> Item {
        guard let version = scan.number(at: entry.content, 1, little: false), version >= 2 else {
            return .other
        }
        let idSize = version == 2 ? 2 : 4
        guard let id = scan.number(at: entry.content + 4, idSize, little: false),
            let type = scan.read(entry.content + 4 + idSize + 2..<entry.content + 4 + idSize + 6),
            let rest = scan.read(entry.content + 4 + idSize + 6..<entry.end)
        else {
            return .other
        }
        switch String(decoding: type, as: UTF8.self) {
        case "Exif":
            return .metadata(id)
        case "mime":
            let strings = rest.split(separator: 0, omittingEmptySubsequences: false)
            let encoding = strings.count > 2 ? strings[2] : []
            return encoding.isEmpty ? .metadata(id) : .compressed
        default:
            return .other
        }
    }

    /// Whether the `iloc` box stores any of `items` in more than one extent or by reference to another item.
    func fragmented(_ location: Box, items: Set<Int>) -> Bool {
        let at = location.content
        guard let version = scan.number(at: at, 1, little: false), let sizes = scan.number(at: at + 4, 1, little: false),
            let moreSizes = scan.number(at: at + 5, 1, little: false)
        else {
            return true
        }
        let offsetSize = sizes >> 4
        let lengthSize = sizes & 0xF
        let baseOffsetSize = moreSizes >> 4
        let indexSize = version == 0 ? 0 : moreSizes & 0xF
        let idSize = version < 2 ? 2 : 4
        var cursor = at + 6
        guard let count = scan.number(at: cursor, idSize, little: false) else {
            return true
        }
        cursor += idSize
        for _ in 0..<min(count, 100_000) {
            guard let id = scan.number(at: cursor, idSize, little: false) else {
                return true
            }
            cursor += idSize
            var method = 0
            if version >= 1 {
                method = (scan.number(at: cursor, 2, little: false) ?? 0) & 0xF
                cursor += 2
            }
            cursor += 2 + baseOffsetSize
            guard let extents = scan.number(at: cursor, 2, little: false) else {
                return true
            }
            cursor += 2 + extents * (indexSize + offsetSize + lengthSize)
            if items.contains(id), extents > 1 || method == 2 {
                return true
            }
        }
        return false
    }
}

/// zlib streams.
private enum Inflate {
    /// `bytes`, a zlib stream without a preset dictionary, inflated; nil when they do not inflate.
    static func zlib(_ bytes: [UInt8]) -> [UInt8]? {
        guard bytes.count > 6, bytes[0] & 0x0F == 8, bytes[1] & 0x20 == 0 else {
            return nil
        }
        let deflated = Data(bytes[2..<(bytes.count - 4)]) as NSData
        guard let inflated = try? deflated.decompressed(using: .zlib) else {
            return nil
        }
        return Array(inflated as Data)
    }
}

/// ImageMagick's hexadecimal raw profiles.
private enum Hex {
    /// The bytes of a raw profile's text: a blank line, the profile's name, its length, then hexadecimal digits.
    static func profile(_ text: [UInt8]) -> [UInt8] {
        let lines = text.split(separator: 0x0A, omittingEmptySubsequences: true)
        let digits = lines.dropFirst(2).flatMap { $0.filter { value(of: $0) != nil } }
        return stride(from: 0, to: digits.count - 1, by: 2).compactMap { index in
            guard let high = value(of: digits[index]), let low = value(of: digits[index + 1]) else {
                return nil
            }
            return high << 4 | low
        }
    }

    /// The value of one hexadecimal digit.
    private static func value(of digit: UInt8) -> UInt8? {
        switch digit {
        case 0x30...0x39: digit - 0x30
        case 0x61...0x66: digit - 0x61 + 10
        case 0x41...0x46: digit - 0x41 + 10
        default: nil
        }
    }
}
