/// The bytes of the design corpus's files (DESIGN.md 5.2: photos of abstract shapes with no faces, a PDF, an audio
/// file, stickers), written by hand so every corpus build and every comparison with tuwunel holds the same bytes on any
/// Mac, with no image, compression or PDF framework (whose output can change with the system) and no pointer: a PNG of
/// 8-bit RGBA rows compressed as one fixed-Huffman deflate block (`CorpusDeflate`), a one-page PDF of filled
/// rectangles, and a WAV of 16-bit samples. The photos compress as a camera's or a screenshot's do, to a few kilobytes,
/// so they stay under the 1 MiB Fabric downloads without asking (ES 1.5.6) as the files people share do.
package enum CorpusFileBytes {
    /// A PNG of `width` by `height` pixels whose colour at each pixel `paint` gives.
    package static func png(width: Int, height: Int, paint: (CorpusPixel) -> CorpusColour) -> [UInt8] {
        var raw: [UInt8] = []
        raw.reserveCapacity(height * (1 + width * 4))
        for y in 0..<height {
            raw.append(0)
            for x in 0..<width {
                let colour = paint(CorpusPixel(x: x, y: y))
                raw += [colour.red, colour.green, colour.blue, colour.alpha]
            }
        }
        var header: [UInt8] = []
        header += bigEndian(UInt32(width))
        header += bigEndian(UInt32(height))
        header += [8, 6, 0, 0, 0]
        return [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A] + chunk("IHDR", header) + chunk("IDAT", CorpusDeflate.zlib(raw, stride: 1 + width * 4)) + chunk("IEND", [])
    }

    /// A one-page US Letter PDF whose page fills `rectangles`, each in its colour.
    package static func pdf(_ rectangles: [CorpusRectangle]) -> [UInt8] {
        let drawing = rectangles.map { rectangle in
            let colour = [rectangle.colour.red, rectangle.colour.green, rectangle.colour.blue].map { component in
                String(Double(component) / 255).prefix(5)
            }
            return "\(colour.joined(separator: " ")) rg \(rectangle.x) \(rectangle.y) \(rectangle.width) \(rectangle.height) re f"
        }.joined(separator: "\n")
        let objects = [
            "<< /Type /Catalog /Pages 2 0 R >>",
            "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Contents 4 0 R /Resources << >> >>",
            "<< /Length \(drawing.utf8.count) >>\nstream\n\(drawing)\nendstream",
        ]
        var text = "%PDF-1.4\n"
        var offsets: [Int] = []
        for (index, object) in objects.enumerated() {
            offsets.append(text.utf8.count)
            text += "\(index + 1) 0 obj\n\(object)\nendobj\n"
        }
        let table = text.utf8.count
        text += "xref\n0 \(objects.count + 1)\n0000000000 65535 f \n"
        for offset in offsets {
            let digits = String(offset)
            text += String(repeating: "0", count: max(0, 10 - digits.count)) + digits + " 00000 n \n"
        }
        text += "trailer\n<< /Size \(objects.count + 1) /Root 1 0 R >>\nstartxref\n\(table)\n%%EOF\n"
        return Array(text.utf8)
    }

    /// One second of a quiet square-ish tone, 8 kHz mono 16-bit PCM, as a WAV file.
    package static func wav() -> [UInt8] {
        wavHeader(sampleBytes: wavRate * 2) + (0..<wavRate).flatMap { index in littleEndian(UInt16(bitPattern: (index / 9).isMultiple(of: 2) ? 900 : -900)) }
    }

    /// The WAV file's sample rate, which is also its sample count (one second).
    private static let wavRate = 8_000

    /// The RIFF header of a mono 16-bit WAV at `wavRate` whose samples take `sampleBytes`.
    private static func wavHeader(sampleBytes: Int) -> [UInt8] {
        Array("RIFF".utf8) + littleEndian(UInt32(36 + sampleBytes)) + Array("WAVEfmt ".utf8) + littleEndian(UInt32(16))
            + littleEndian(UInt16(1)) + littleEndian(UInt16(1)) + littleEndian(UInt32(wavRate)) + littleEndian(UInt32(wavRate * 2))
            + littleEndian(UInt16(2)) + littleEndian(UInt16(16)) + Array("data".utf8) + littleEndian(UInt32(sampleBytes))
    }

    /// A PNG chunk: length, type, data and the CRC of type and data.
    private static func chunk(_ type: String, _ data: [UInt8]) -> [UInt8] {
        let typed = Array(type.utf8) + data
        return bigEndian(UInt32(data.count)) + typed + bigEndian(crc32(typed))
    }

    /// The CRC-32 of `bytes` (ISO 3309, as PNG uses it).
    private static func crc32(_ bytes: [UInt8]) -> UInt32 {
        var crc: UInt32 = 0xFFFF_FFFF
        for byte in bytes {
            crc ^= UInt32(byte)
            for _ in 0..<8 {
                crc = (crc & 1) == 1 ? (crc >> 1) ^ 0xEDB8_8320 : crc >> 1
            }
        }
        return ~crc
    }

    /// The Adler-32 of `bytes`.
    static func adler32(_ bytes: [UInt8]) -> UInt32 {
        var low: UInt32 = 1
        var high: UInt32 = 0
        for byte in bytes {
            low = (low &+ UInt32(byte)) % 65_521
            high = (high &+ low) % 65_521
        }
        return (high << 16) | low
    }

    /// `value`'s bytes, most significant first.
    static func bigEndian<Value: FixedWidthInteger>(_ value: Value) -> [UInt8] {
        (0..<(Value.bitWidth / 8)).reversed().map { UInt8(truncatingIfNeeded: value >> ($0 * 8)) }
    }

    /// `value`'s bytes, least significant first.
    private static func littleEndian<Value: FixedWidthInteger>(_ value: Value) -> [UInt8] {
        (0..<(Value.bitWidth / 8)).map { UInt8(truncatingIfNeeded: value >> ($0 * 8)) }
    }
}

/// A zlib stream of one fixed-Huffman deflate block (RFC 1950, RFC 1951 3.2.6), with only two kinds of match: the bytes
/// of the pixel before (distance 4) and of the row above (distance `stride`), which is all a picture of flat shapes
/// needs to shrink a hundredfold. Greedy and deterministic: the same bytes always give the same stream.
enum CorpusDeflate {
    /// `data` compressed, rows of `stride` bytes, with the zlib header and the Adler-32 of `data`.
    static func zlib(_ data: [UInt8], stride: Int) -> [UInt8] {
        var bits = BitWriter()
        bits.write(1, count: 1)
        bits.write(1, count: 2)
        var index = 0
        while index < data.count {
            let match = longestMatch(in: data, at: index, distances: [4, stride])
            if match.length >= 3 {
                writeLength(match.length, into: &bits)
                writeDistance(match.distance, into: &bits)
                index += match.length
            } else {
                writeLiteral(Int(data[index]), into: &bits)
                index += 1
            }
        }
        writeLiteral(256, into: &bits)
        return [0x78, 0x01] + bits.finished + CorpusFileBytes.bigEndian(CorpusFileBytes.adler32(data))
    }

    /// The longest run from `index`, at most 258 bytes, that repeats the bytes one of `distances` back.
    private static func longestMatch(in data: [UInt8], at index: Int, distances: [Int]) -> DeflateMatch {
        var best = DeflateMatch(length: 0, distance: 0)
        for distance in distances where distance > 0 && distance <= index && distance <= 32_768 {
            var length = 0
            while length < 258, index + length < data.count, data[index + length] == data[index + length - distance] {
                length += 1
            }
            if length > best.length {
                best = DeflateMatch(length: length, distance: distance)
            }
        }
        return best
    }

    /// Writes literal or length symbol `symbol` with the fixed code of RFC 1951 3.2.6.
    private static func writeLiteral(_ symbol: Int, into bits: inout BitWriter) {
        switch symbol {
        case 0...143: bits.writeCode(0x30 + symbol, count: 8)
        case 144...255: bits.writeCode(0x190 + symbol - 144, count: 9)
        case 256...279: bits.writeCode(symbol - 256, count: 7)
        default: bits.writeCode(0xC0 + symbol - 280, count: 8)
        }
    }

    /// The base lengths of the length symbols 257 to 285.
    private static let lengthBases = [3, 4, 5, 6, 7, 8, 9, 10, 11, 13, 15, 17, 19, 23, 27, 31, 35, 43, 51, 59, 67, 83, 99, 115, 131, 163, 195, 227, 258]
    /// The extra bits of the length symbols 257 to 285.
    private static let lengthExtra = [0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2, 2, 3, 3, 3, 3, 4, 4, 4, 4, 5, 5, 5, 5, 0]
    /// The base distances of the distance codes 0 to 29.
    private static let distanceBases = [
        1, 2, 3, 4, 5, 7, 9, 13, 17, 25, 33, 49, 65, 97, 129, 193, 257, 385, 513, 769, 1_025, 1_537, 2_049, 3_073, 4_097, 6_145, 8_193, 12_289,
        16_385, 24_577,
    ]
    /// The extra bits of the distance codes 0 to 29.
    private static let distanceExtra = [0, 0, 0, 0, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6, 6, 7, 7, 8, 8, 9, 9, 10, 10, 11, 11, 12, 12, 13, 13]

    /// Writes a match length of 3 to 258.
    private static func writeLength(_ length: Int, into bits: inout BitWriter) {
        let code = (lengthBases.lastIndex { $0 <= length }) ?? 0
        writeLiteral(257 + code, into: &bits)
        bits.write(length - lengthBases[code], count: lengthExtra[code])
    }

    /// Writes a match distance of 1 to 32,768 with the fixed five-bit distance codes.
    private static func writeDistance(_ distance: Int, into bits: inout BitWriter) {
        let code = (distanceBases.lastIndex { $0 <= distance }) ?? 0
        bits.writeCode(code, count: 5)
        bits.write(distance - distanceBases[code], count: distanceExtra[code])
    }
}

/// A match the deflate writer found.
private struct DeflateMatch {
    /// How many bytes repeat.
    let length: Int
    /// How far back they repeat from.
    let distance: Int
}

/// Bits packed into bytes least significant first, as deflate packs them.
private struct BitWriter {
    /// The finished bytes.
    private(set) var bytes: [UInt8] = []
    /// The bits not yet in a byte.
    private var pending: UInt32 = 0
    /// How many bits `pending` holds.
    private var count = 0

    /// The packed bytes, the last one padded with zeros.
    var finished: [UInt8] {
        count > 0 ? bytes + [UInt8(truncatingIfNeeded: pending)] : bytes
    }

    /// Writes the low `width` bits of `value`, least significant first (header fields and extra bits).
    mutating func write(_ value: Int, count width: Int) {
        for bit in 0..<width {
            pending |= UInt32((value >> bit) & 1) << UInt32(count)
            count += 1
            if count == 8 {
                bytes.append(UInt8(truncatingIfNeeded: pending))
                pending = 0
                count = 0
            }
        }
    }

    /// Writes the `width`-bit Huffman code `code`, most significant bit first.
    mutating func writeCode(_ code: Int, count width: Int) {
        for bit in (0..<width).reversed() {
            write((code >> bit) & 1, count: 1)
        }
    }
}

/// One pixel's place in a picture, from the top left.
package struct CorpusPixel: Sendable, Equatable {
    /// The column.
    package let x: Int
    /// The row.
    package let y: Int
}

/// An sRGB colour with alpha, 8 bits per component.
package struct CorpusColour: Sendable, Equatable {
    /// Red.
    package let red: UInt8
    /// Green.
    package let green: UInt8
    /// Blue.
    package let blue: UInt8
    /// Alpha; 0 is clear.
    package let alpha: UInt8

    /// A colour from its components.
    package init(red: UInt8, green: UInt8, blue: UInt8, alpha: UInt8 = 255) {
        self.red = red
        self.green = green
        self.blue = blue
        self.alpha = alpha
    }

    /// No colour at all.
    package static let clear = CorpusColour(red: 0, green: 0, blue: 0, alpha: 0)
}

/// A filled rectangle of a PDF page, in points from the bottom left.
package struct CorpusRectangle: Sendable, Equatable {
    /// The left edge.
    package let x: Int
    /// The bottom edge.
    package let y: Int
    /// The width.
    package let width: Int
    /// The height.
    package let height: Int
    /// The fill.
    package let colour: CorpusColour

    /// A rectangle from its parts.
    package init(x: Int, y: Int, width: Int, height: Int, colour: CorpusColour) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
        self.colour = colour
    }
}
