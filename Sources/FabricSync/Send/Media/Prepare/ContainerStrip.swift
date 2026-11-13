internal import FabricAPI
internal import FabricJSON

/// A picture's container rewritten by hand without any of its metadata (ES 1.5.7): the lossless way for a format whose
/// ImageIO copy keeps its location (a PNG's `eXIf` chunk survives every option of `CGImageDestinationCopyImageSource`).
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

    /// Writes the PNG of `source` into `stream` with only `pngKept` chunks and, when `orientation` is not 1, an `eXIf`
    /// chunk holding only it after the header; false (nothing useful written) when `source` is not a well-formed PNG.
    static func png(
        _ source: some JSONByteSource, orientation: Int, into stream: inout StagingStream
    ) throws(AttachmentPreparationFailure) -> Bool {
        let total = source.byteCount
        guard total > 8, try read(source, 0..<8) == pngSignature else {
            return false
        }
        try write(pngSignature, into: &stream)
        var offset = 8
        while offset + 12 <= total {
            let header = try read(source, offset..<offset + 8)
            let length = header[0..<4].reduce(0) { $0 << 8 | Int($1) }
            let kind = String(decoding: header[4..<8], as: UTF8.self)
            let end = offset + 12 + length
            guard end <= total else {
                return false
            }
            if pngKept.contains(kind) {
                for start in stride(from: offset, to: end, by: piece) {
                    try write(try read(source, start..<min(start + piece, end)), into: &stream)
                }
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

    /// Four big-endian bytes.
    private static func bigEndian(_ value: UInt32) -> [UInt8] {
        [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: value >> $0) }
    }

    /// The bytes of `range` of `source`.
    private static func read(_ source: some JSONByteSource, _ range: Range<Int>) throws(AttachmentPreparationFailure) -> [UInt8] {
        do {
            return try source.read(range)
        } catch {
            throw .unreadable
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
