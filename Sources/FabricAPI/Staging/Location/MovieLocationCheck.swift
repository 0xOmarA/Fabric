internal import FabricCore
package import FabricCrypto
package import FabricJSON
package import Foundation

/// Whether a video or audio file about to be sent still says where it was recorded (ES 1.5.7), in any container the
/// app sends audio and video in: an ISO base media file through `MovieLocationCheck`, and three containers with no
/// standard place for a location, read only far enough to show they hold no metadata at all: a WAVE file of only format,
/// data and other sample chunks, an AIFF file of only common, sound and marker chunks, and MPEG audio without ID3 or
/// APE tags. Any other container, or one of these with any other chunk or tag, is unreadable, so it counts as located.
package enum MediaLocationCheck {
    /// Every trace of a location in `source`; empty when it carries none.
    package static func traces(in source: some JSONByteSource) -> Set<LocationTrace> {
        guard let head = try? source.read(0..<min(12, source.byteCount)), head.count >= 4 else {
            return [.unreadableMetadata(.mediaContainer)]
        }
        if MovieLocationCheck.isMovie(head) {
            return MovieLocationCheck.traces(in: source)
        }
        if head.count == 12, head.starts(with: Array("RIFF".utf8)), head[8..<12].elementsEqual("WAVE".utf8) {
            return chunks(of: source, from: 12, sizeIsLittleEndian: true, allowed: waveChunks)
        }
        if head.count == 12, head.starts(with: Array("FORM".utf8)), head[8..<12].elementsEqual("AIFF".utf8) || head[8..<12].elementsEqual("AIFC".utf8) {
            return chunks(of: source, from: 12, sizeIsLittleEndian: false, allowed: aiffChunks)
        }
        if head[0] == 0xFF, head[1] & 0xE0 == 0xE0 {
            return mpegAudio(source)
        }
        return [.unreadableMetadata(.mediaContainer)]
    }

    /// Every trace of a location in `data`.
    package static func traces(in data: Data) -> Set<LocationTrace> {
        traces(in: MemoryByteSource(data: data))
    }

    /// The WAVE chunks that hold only sound and its description.
    static let waveChunks: Set<String> = ["fmt ", "data", "fact", "cue ", "smpl", "inst", "PEAK", "JUNK", "junk", "pad ", "FLLR"]
    /// The AIFF chunks that hold only sound and its description.
    static let aiffChunks: Set<String> = ["COMM", "SSND", "FVER", "MARK", "INST"]

    /// Unreadable when any chunk after `start` is not `allowed` or the chunks do not parse.
    private static func chunks(
        of source: some JSONByteSource, from start: Int, sizeIsLittleEndian: Bool, allowed: Set<String>
    ) -> Set<LocationTrace> {
        var offset = start
        while offset + 8 <= source.byteCount {
            guard let header = try? source.read(offset..<offset + 8) else {
                return [.unreadableMetadata(.mediaContainer)]
            }
            let sizeBytes = Array(header[4..<8])
            let size = (sizeIsLittleEndian ? sizeBytes.reversed() : sizeBytes).reduce(0) { $0 << 8 | Int($1) }
            guard allowed.contains(String(decoding: header[0..<4], as: Unicode.ASCII.self)) else {
                return [.unreadableMetadata(.mediaContainer)]
            }
            offset += 8 + size + size % 2
        }
        return offset >= source.byteCount ? [] : [.unreadableMetadata(.mediaContainer)]
    }

    /// Unreadable when MPEG audio ends in an ID3v1 or APE tag (it does not start with ID3v2, or it would not start with
    /// a frame).
    private static func mpegAudio(_ source: some JSONByteSource) -> Set<LocationTrace> {
        let tailStart = max(0, source.byteCount - 160)
        guard let tail = try? source.read(tailStart..<source.byteCount) else {
            return [.unreadableMetadata(.mediaContainer)]
        }
        let id3 = tail.count >= 128 && tail[(tail.count - 128)...].starts(with: Array("TAG".utf8))
        let ape = Data(tail).range(of: Data("APETAGEX".utf8)) != nil
        return id3 || ape ? [.unreadableMetadata(.id3)] : []
    }
}

/// Whether a video or audio file about to be sent still says where it was recorded (ES 1.5.7): the check of the staged
/// bytes, read without AVFoundation, which exported them. It walks the boxes of an ISO base media file (QuickTime
/// `.mov`, MPEG-4 `.mp4`, `.m4a`, `.m4v`, 3GPP) and reports:
/// - a QuickTime user-data location (`©xyz`) and a 3GPP location (`loci`), at any depth;
/// - a QuickTime metadata key that names a location (`com.apple.quicktime.location.ISO6709`, `….location.name` and the
///   rest of `….location.*`), in the movie's or a track's `keys` and in a timed metadata track's key table;
/// - an XMP packet (QuickTime `XMP_`, MPEG-4's XMP `uuid` box) that names coordinates or a place (`LocationCheck`);
/// - and, as unreadable, a file that is not an ISO base media file, an ID3 box, a Nero chapter list (`chpl`), a timed
///   metadata track of a format other than Apple's (a camera's telemetry, which may hold GPS), and any track whose kind
///   is not picture, sound, timecode or metadata (`trackKinds`): a subtitle, caption or text track (where drones write
///   their GPS), a QuickTime chapter track. The kinds are read from the file's own track table, so a track AVFoundation
///   does not list is judged too.
///
/// The media data itself (`mdat`) is not read: samples carry no metadata of their own except a timed metadata track's,
/// which is judged by its format.
///
/// ```swift
/// let traces = MovieLocationCheck.traces(in: try FileByteSource(url: staged))
/// ```
package enum MovieLocationCheck {
    /// Every trace of a location in `source`; empty when it carries none.
    package static func traces(in source: some JSONByteSource) -> Set<LocationTrace> {
        var walk = MovieWalk(source: source)
        walk.run()
        return walk.traces
    }

    /// Every trace of a location in `data`.
    package static func traces(in data: Data) -> Set<LocationTrace> {
        traces(in: MemoryByteSource(data: data))
    }

    /// Whether `prefix` (a file's first bytes) starts an ISO base media file, the containers this check reads.
    package static func isMovie(_ prefix: [UInt8]) -> Bool {
        guard prefix.count >= 8 else {
            return false
        }
        return MovieWalk.topLevel.contains(String(decoding: prefix[4..<8], as: UTF8.self))
    }
}

/// One walk of a movie's boxes.
private struct MovieWalk {
    /// The bytes.
    let source: any JSONByteSource
    /// What was found.
    var traces: Set<LocationTrace> = []

    /// The box types a movie file may start with or hold at its top level.
    static let topLevel: Set<String> = [
        "ftyp", "moov", "mdat", "free", "skip", "wide", "uuid", "pnot", "meta", "moof", "mfra", "sidx", "styp", "pdin", "prfl", "junk",
    ]
    /// The boxes whose content is boxes.
    static let containers: Set<String> = ["moov", "trak", "mdia", "minf", "stbl", "udta", "edts", "dinf", "ilst", "tref", "moof", "traf", "mvex"]
    /// MPEG-4's XMP box: `uuid` with this extended type.
    static let xmpUUID: [UInt8] = [0xBE, 0x7A, 0xCF, 0xCB, 0x97, 0xA9, 0x42, 0xE8, 0x9C, 0x71, 0x99, 0x94, 0x91, 0xE3, 0xAF, 0xAC]
    /// The most metadata box bytes read at once.
    static let metadataLimit = 16 << 20

    /// A walk of `source`.
    init(source: some JSONByteSource) {
        self.source = source
    }

    /// Walks the file.
    mutating func run() {
        guard let head = read(0..<min(8, source.byteCount)), MovieLocationCheck.isMovie(head) else {
            traces.insert(.unreadableMetadata(.mediaContainer))
            return
        }
        walk(from: 0, to: source.byteCount, depth: 0, handler: nil)
    }

    /// The bytes of `range`, or nil when they cannot be read.
    func read(_ range: Range<Int>) -> [UInt8]? {
        guard range.lowerBound >= 0, range.upperBound <= source.byteCount else {
            return nil
        }
        return try? source.read(range)
    }

    /// A big-endian number of `count` bytes at `offset`.
    func number(at offset: Int, _ count: Int) -> Int? {
        read(offset..<offset + count).map { $0.reduce(0) { $0 << 8 | Int($1) } }
    }

    /// Walks the boxes between `start` and `end`; `handler` is the enclosing track's handler type, once read.
    mutating func walk(from start: Int, to end: Int, depth: Int, handler: String?) {
        guard depth < 16 else {
            traces.insert(.unreadableMetadata(.mediaContainer))
            return
        }
        var offset = start
        var trackHandler = handler
        while offset + 8 <= end {
            guard var size = number(at: offset, 4), let typeBytes = read(offset + 4..<offset + 8) else {
                traces.insert(.unreadableMetadata(.mediaContainer))
                return
            }
            var header = 8
            if size == 1 {
                guard let large = number(at: offset + 8, 8) else {
                    traces.insert(.unreadableMetadata(.mediaContainer))
                    return
                }
                size = large
                header = 16
            } else if size == 0 {
                size = end - offset
            }
            guard size >= header, offset + size <= end else {
                traces.insert(.unreadableMetadata(.mediaContainer))
                return
            }
            let type = String(decoding: typeBytes, as: Unicode.ASCII.self)
            let content = offset + header
            let boxEnd = offset + size
            if typeBytes == [0xA9, 0x78, 0x79, 0x7A] || type == "loci" {
                traces.insert(.movieLocation)
            }
            switch type {
            case "trak":
                checkTrackKind(content, to: boxEnd)
                walk(from: content, to: boxEnd, depth: depth + 1, handler: nil)
            case _ where Self.containers.contains(type):
                walk(from: content, to: boxEnd, depth: depth + 1, handler: trackHandler)
            case "meta":
                let fullBox = number(at: content, 4) == 0
                walk(from: content + (fullBox ? 4 : 0), to: boxEnd, depth: depth + 1, handler: trackHandler)
            case "hdlr":
                trackHandler = read(content + 8..<content + 12).map { String(decoding: $0, as: Unicode.ASCII.self) }
            case "keys":
                checkKeys(content + 8, to: boxEnd)
            case "stsd":
                checkSampleEntries(content + 8, to: boxEnd, handler: trackHandler, depth: depth)
            case "XMP_":
                checkXMP(content..<boxEnd)
            case "uuid":
                if read(content..<content + 16) == Self.xmpUUID {
                    checkXMP(content + 16..<boxEnd)
                }
            case "chpl":
                traces.insert(.unreadableMetadata(.movieTrack))
            case "ID32":
                traces.insert(.unreadableMetadata(.id3))
            default:
                break
            }
            offset = boxEnd
        }
    }

    /// The track kinds (handler types) a sent video or recording may hold: picture (`vide`, and `auxv` for depth or
    /// alpha), sound (`soun`), timecode (`tmcd`) and metadata (`meta`, whose format `checkSampleEntries` judges). Every
    /// other kind (text, subtitles, captions, chapters, hints, a maker's own) may carry words or coordinates the check
    /// does not read.
    static let trackKinds: Set<String> = ["vide", "auxv", "soun", "tmcd", "meta"]

    /// Records an unreadable track when the track between `start` and `end` has no media handler or one whose kind is
    /// not in `trackKinds`, read from the file's own track table (`trak/mdia/hdlr`), whatever AVFoundation lists.
    mutating func checkTrackKind(_ start: Int, to end: Int) {
        guard let media = child("mdia", from: start, to: end), let handler = child("hdlr", from: media.lowerBound, to: media.upperBound),
            let kind = read(handler.lowerBound + 8..<handler.lowerBound + 12).map({ String(decoding: $0, as: Unicode.ASCII.self) }),
            Self.trackKinds.contains(kind)
        else {
            traces.insert(.unreadableMetadata(.movieTrack))
            return
        }
    }

    /// The content of the first child box of `type` between `start` and `end`.
    func child(_ type: String, from start: Int, to end: Int) -> Range<Int>? {
        var offset = start
        while offset + 8 <= end, let size = number(at: offset, 4), size >= 8, offset + size <= end, let kind = read(offset + 4..<offset + 8) {
            if String(decoding: kind, as: Unicode.ASCII.self) == type {
                return offset + 8..<offset + size
            }
            offset += size
        }
        return nil
    }

    /// Checks a QuickTime `keys` table (after its version, flags and count): each key is a size, a namespace and the
    /// key's text.
    mutating func checkKeys(_ start: Int, to end: Int) {
        var offset = start
        while offset + 8 <= end {
            guard let size = number(at: offset, 4), size >= 8, offset + size <= end else {
                traces.insert(.unreadableMetadata(.mediaContainer))
                return
            }
            checkKey(offset + 8..<offset + size)
            offset += size
        }
    }

    /// Records a location when the key text in `range` names one.
    mutating func checkKey(_ range: Range<Int>) {
        guard let key = read(range.lowerBound..<min(range.upperBound, range.lowerBound + 512)) else {
            traces.insert(.unreadableMetadata(.mediaContainer))
            return
        }
        if String(decoding: key, as: UTF8.self).lowercased().contains("location") {
            traces.insert(.movieLocation)
        }
    }

    /// Checks a track's sample descriptions: a timed metadata track is readable only in Apple's format (`mebx`), whose
    /// key table (`keys` of `keyd` boxes) is checked like a movie's keys.
    mutating func checkSampleEntries(_ start: Int, to end: Int, handler: String?, depth: Int) {
        guard handler == "meta" else {
            return
        }
        var offset = start
        while offset + 8 <= end {
            guard let size = number(at: offset, 4), size >= 16, offset + size <= end, let format = read(offset + 4..<offset + 8) else {
                traces.insert(.unreadableMetadata(.movieTrack))
                return
            }
            guard String(decoding: format, as: Unicode.ASCII.self) == "mebx" else {
                traces.insert(.unreadableMetadata(.movieTrack))
                offset += size
                continue
            }
            checkMetadataKeyTable(offset + 16, to: offset + size)
            offset += size
        }
    }

    /// Checks the boxes of an `mebx` sample entry: its `keys` box holds one box per key, each with a `keyd` box of the
    /// key's namespace and text.
    mutating func checkMetadataKeyTable(_ start: Int, to end: Int) {
        var offset = start
        while offset + 8 <= end {
            guard let size = number(at: offset, 4), size >= 8, offset + size <= end, let type = read(offset + 4..<offset + 8) else {
                traces.insert(.unreadableMetadata(.movieTrack))
                return
            }
            if String(decoding: type, as: Unicode.ASCII.self) == "keys" {
                var key = offset + 8
                while key + 8 <= offset + size {
                    guard let keySize = number(at: key, 4), keySize >= 8, key + keySize <= offset + size else {
                        traces.insert(.unreadableMetadata(.movieTrack))
                        return
                    }
                    checkKey(key + 8..<key + keySize)
                    key += keySize
                }
            }
            offset += size
        }
    }

    /// Checks an XMP packet for coordinates or a place.
    mutating func checkXMP(_ range: Range<Int>) {
        guard range.count <= Self.metadataLimit, let packet = read(range) else {
            traces.insert(.unreadableMetadata(.mediaContainer))
            return
        }
        traces.formUnion(LocationCheck.traces(in: Data(packet)))
    }
}

extension MediaLocationCheck {
    /// What the check finds in the plaintext of `staged`, read back from its file through the attachment's key after the
    /// file's hash matched.
    package static func traces(ofStaged staged: StagedCiphertext) throws(AttachmentRangeFailure) -> Set<LocationTrace> {
        let source: FileByteSource
        do {
            source = try FileByteSource(url: staged.file.url)
        } catch {
            throw .unreadable
        }
        return traces(in: StagedPlaintextSource(reader: try AttachmentRangeReader(source: source, encryption: staged.encryption)))
    }
}

/// Staged ciphertext read as plaintext by range.
private struct StagedPlaintextSource: JSONByteSource {
    /// The decrypting reader.
    let reader: AttachmentRangeReader

    /// The plaintext's length.
    var byteCount: Int { reader.byteCount }

    /// The plaintext of `range`.
    func read(_ range: Range<Int>) throws(JSONByteSourceError) -> [UInt8] {
        do {
            return try reader.plaintext(range)
        } catch {
            throw .unreadable(offset: range.lowerBound)
        }
    }
}
