internal import FabricAPI
internal import FabricJSON

/// A picture's container rewritten by hand without any of its metadata (ES 1.5.7): the lossless way for a format whose
/// ImageIO copy keeps its location (a PNG's `eXIf` chunk survives every option of `CGImageDestinationCopyImageSource`)
/// or that ImageIO cannot copy at all (GIF, and WebP, which it cannot write).
/// The image data is copied byte for byte, so no pixel is decoded, an animation keeps its frames and timing, and the
/// agent's decode budget is not touched; only chunks known to describe the image itself are kept, and the orientation
/// goes into a new EXIF block of that one field.
enum ContainerStrip {
    /// The PNG signature.
    static let pngSignature: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]

    /// The PNG chunks that describe the image (structure, pixels, colour, transparency, density, animation); every other
    /// chunk, text and EXIF included, is left out.
    static let pngKept: Set<String> = [
        "IHDR", "PLTE", "IDAT", "IEND", "tRNS", "cHRM", "gAMA", "iCCP", "sBIT", "sRGB", "cICP", "mDCV", "cLLI", "bKGD", "hIST", "pHYs",
        "sPLT", "acTL", "fcTL", "fdAT",
    ]

    /// The bytes copied at a time.
    private static let piece = 1 << 20

    /// Writes the picture of `source` into `stream` without its metadata when its container is one this rewrites (PNG,
    /// GIF, WebP); false (nothing useful written) for any other container or a malformed file.
    static func strip(
        _ source: some JSONByteSource, orientation: Int, into stream: inout StagingStream
    ) throws(AttachmentPreparationFailure) -> Bool {
        var bytes = CachedBytes(source)
        let head = try bytes.read(0..<min(12, bytes.count))
        if head.starts(with: pngSignature) {
            return try png(&bytes, orientation: orientation, into: &stream)
        }
        if head.starts(with: Array("GIF8".utf8)) {
            return try gif(&bytes, into: &stream)
        }
        if head.count == 12, head.starts(with: Array("RIFF".utf8)), head[8..<12].elementsEqual("WEBP".utf8) {
            return try webp(&bytes, orientation: orientation, into: &stream)
        }
        return false
    }

    /// Writes the PNG of `bytes` with only `pngKept` chunks and, when `orientation` is not 1, an `eXIf` chunk holding
    /// only it after the header.
    private static func png(
        _ bytes: inout CachedBytes, orientation: Int, into stream: inout StagingStream
    ) throws(AttachmentPreparationFailure) -> Bool {
        try write(pngSignature, into: &stream)
        var offset = 8
        while offset + 12 <= bytes.count {
            let header = try bytes.read(offset..<offset + 8)
            let length = header[0..<4].reduce(0) { $0 << 8 | Int($1) }
            let kind = String(decoding: header[4..<8], as: UTF8.self)
            let end = offset + 12 + length
            guard end <= bytes.count else {
                return false
            }
            if pngKept.contains(kind) {
                try copy(&bytes, offset..<end, into: &stream)
                if kind == "IHDR", orientation != 1 {
                    try write(chunk("eXIf", orientationEXIF(orientation)), into: &stream)
                }
            }
            offset = end
            if kind == "IEND" {
                return true
            }
        }
        return false
    }

    /// The GIF application extensions that describe the animation or the colours; every other extension (XMP and any
    /// other application's data, comments, plain text) is left out.
    static let gifApplications: Set<String> = ["NETSCAPE2.0", "ANIMEXTS1.0", "ICCRGBG1012"]

    /// Writes the GIF of `bytes` with its header, colour tables, graphic control extensions, `gifApplications` and
    /// image data, byte for byte.
    private static func gif(_ bytes: inout CachedBytes, into stream: inout StagingStream) throws(AttachmentPreparationFailure) -> Bool {
        guard bytes.count >= 13 else {
            return false
        }
        let screen = try bytes.byte(at: 10)
        var offset = 13 + (screen & 0x80 != 0 ? 3 << (Int(screen & 7) + 1) : 0)
        try copy(&bytes, 0..<offset, into: &stream)
        while offset < bytes.count {
            switch try bytes.byte(at: offset) {
            case 0x21:
                let label = try bytes.byte(at: offset + 1)
                guard let end = try subBlocksEnd(&bytes, from: offset + 2) else {
                    return false
                }
                var kept = label == 0xF9
                if label == 0xFF, try bytes.byte(at: offset + 2) == 11 {
                    kept = gifApplications.contains(String(decoding: try bytes.read(offset + 3..<offset + 14), as: UTF8.self))
                }
                if kept {
                    try copy(&bytes, offset..<end, into: &stream)
                }
                offset = end
            case 0x2C:
                let packed = try bytes.byte(at: offset + 9)
                let data = offset + 10 + (packed & 0x80 != 0 ? 3 << (Int(packed & 7) + 1) : 0) + 1
                guard let end = try subBlocksEnd(&bytes, from: data) else {
                    return false
                }
                try copy(&bytes, offset..<end, into: &stream)
                offset = end
            case 0x3B:
                try write([0x3B], into: &stream)
                return true
            default:
                return false
            }
        }
        return false
    }

    /// Where the GIF sub-blocks starting at `offset` end, after their zero terminator; nil past the file's end.
    private static func subBlocksEnd(_ bytes: inout CachedBytes, from offset: Int) throws(AttachmentPreparationFailure) -> Int? {
        var cursor = offset
        while cursor < bytes.count {
            let length = Int(try bytes.byte(at: cursor))
            cursor += 1 + length
            if length == 0 {
                return cursor
            }
        }
        return nil
    }

    /// Writes the WebP of `bytes` without its EXIF and XMP chunks, the extended header's flags for them cleared, and,
    /// when the file has an extended header and `orientation` is not 1, an EXIF chunk holding only it.
    private static func webp(
        _ bytes: inout CachedBytes, orientation: Int, into stream: inout StagingStream
    ) throws(AttachmentPreparationFailure) -> Bool {
        var chunks: [(kind: String, range: Range<Int>)] = []
        var offset = 12
        while offset + 8 <= bytes.count {
            let header = try bytes.read(offset..<offset + 8)
            let length = header[4..<8].reversed().reduce(0) { $0 << 8 | Int($1) }
            let end = offset + 8 + length + length % 2
            guard end <= bytes.count else {
                return false
            }
            chunks.append((String(decoding: header[0..<4], as: UTF8.self), offset..<end))
            offset = end
        }
        let kept = chunks.filter { $0.kind != "EXIF" && $0.kind != "XMP " }
        let extended = kept.first?.kind == "VP8X"
        let exif = extended && orientation != 1 ? riffChunk("EXIF", orientationEXIF(orientation)) : []
        let size = 4 + kept.reduce(0) { $0 + $1.range.count } + exif.count
        try write(Array("RIFF".utf8) + littleEndian(UInt32(size)) + Array("WEBP".utf8), into: &stream)
        for chunk in kept {
            if chunk.kind == "VP8X" {
                var header = try bytes.read(chunk.range)
                guard header.count > 8 else {
                    return false
                }
                header[8] &= ~0x0C
                header[8] |= exif.isEmpty ? 0 : 0x08
                try write(header, into: &stream)
            } else {
                try copy(&bytes, chunk.range, into: &stream)
            }
        }
        try write(exif, into: &stream)
        return true
    }

    /// A big-endian EXIF block of one field, the orientation.
    static func orientationEXIF(_ orientation: Int) -> [UInt8] {
        let value = UInt8(clamping: orientation)
        return [0x4D, 0x4D, 0, 0x2A, 0, 0, 0, 8, 0, 1, 0x01, 0x12, 0, 3, 0, 0, 0, 1, 0, value, 0, 0, 0, 0, 0, 0]
    }

    /// A PNG chunk of `kind` holding `data`, with its length and CRC.
    static func chunk(_ kind: String, _ data: [UInt8]) -> [UInt8] {
        let typed = Array(kind.utf8) + data
        return bigEndian(UInt32(data.count)) + typed + bigEndian(crc32(typed))
    }

    /// The CRC-32 PNG uses.
    static func crc32(_ bytes: [UInt8]) -> UInt32 {
        var crc: UInt32 = 0xFFFF_FFFF
        for byte in bytes {
            crc ^= UInt32(byte)
            for _ in 0..<8 {
                crc = crc & 1 == 1 ? (crc >> 1) ^ 0xEDB8_8320 : crc >> 1
            }
        }
        return ~crc
    }

    /// A RIFF chunk of `kind` holding `data`, padded to an even length.
    static func riffChunk(_ kind: String, _ data: [UInt8]) -> [UInt8] {
        Array(kind.utf8) + littleEndian(UInt32(data.count)) + data + (data.count % 2 == 1 ? [0] : [])
    }

    /// Four little-endian bytes.
    private static func littleEndian(_ value: UInt32) -> [UInt8] {
        [0, 8, 16, 24].map { UInt8(truncatingIfNeeded: value >> $0) }
    }

    /// Four big-endian bytes.
    private static func bigEndian(_ value: UInt32) -> [UInt8] {
        [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: value >> $0) }
    }

    /// Copies `range` of `bytes` to `stream` in pieces.
    private static func copy(_ bytes: inout CachedBytes, _ range: Range<Int>, into stream: inout StagingStream) throws(AttachmentPreparationFailure) {
        for start in stride(from: range.lowerBound, to: range.upperBound, by: piece) {
            try write(try bytes.read(start..<min(start + piece, range.upperBound)), into: &stream)
        }
    }

    /// Appends `bytes` to `stream`.
    private static func write(_ bytes: [UInt8], into stream: inout StagingStream) throws(AttachmentPreparationFailure) {
        do {
            try stream.write(bytes)
        } catch {
            throw AttachmentPreparationFailure(error)
        }
    }
}

/// A byte source read through a window of one piece, so walking a container's small headers does not read the file a
/// few bytes at a time.
private struct CachedBytes {
    /// The bytes.
    let source: any JSONByteSource
    /// The window's first offset.
    private var start = 0
    /// The window.
    private var window: [UInt8] = []

    /// Bytes of `source`.
    init(_ source: some JSONByteSource) {
        self.source = source
    }

    /// The length.
    var count: Int { source.byteCount }

    /// The byte at `offset`.
    mutating func byte(at offset: Int) throws(AttachmentPreparationFailure) -> UInt8 {
        guard offset >= 0, offset < count else {
            throw .unreadable
        }
        if offset < start || offset >= start + window.count {
            start = offset
            window = try read(offset..<min(offset + 1 << 16, count))
        }
        return window[offset - start]
    }

    /// The bytes of `range`, which must lie within the file.
    func read(_ range: Range<Int>) throws(AttachmentPreparationFailure) -> [UInt8] {
        guard range.lowerBound >= 0, range.upperBound <= count else {
            throw .unreadable
        }
        do {
            return try source.read(range)
        } catch {
            throw .unreadable
        }
    }
}
