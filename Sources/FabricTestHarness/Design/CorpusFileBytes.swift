/// The bytes of the design corpus's files (DESIGN.md 5.2: photos of abstract shapes with no faces, a PDF, an audio
/// file, stickers), written by hand so every corpus build and every comparison with tuwunel holds the same bytes on any
/// Mac, with no image or PDF framework (whose output can change with the system) and no pointer: a PNG of 8-bit RGBA
/// rows in stored deflate blocks, a one-page PDF of filled rectangles, and a WAV of 16-bit samples.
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
        return [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A] + chunk("IHDR", header) + chunk("IDAT", zlibStored(raw)) + chunk("IEND", [])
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

    /// `data` as a zlib stream of stored (uncompressed) deflate blocks with its Adler-32.
    private static func zlibStored(_ data: [UInt8]) -> [UInt8] {
        var out: [UInt8] = [0x78, 0x01]
        var start = 0
        repeat {
            let end = min(start + 65_535, data.count)
            let length = UInt16(end - start)
            out.append(end == data.count ? 1 : 0)
            out += littleEndian(length) + littleEndian(~length)
            out += data[start..<end]
            start = end
        } while start < data.count
        return out + bigEndian(adler32(data))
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
    private static func adler32(_ bytes: [UInt8]) -> UInt32 {
        var low: UInt32 = 1
        var high: UInt32 = 0
        for byte in bytes {
            low = (low &+ UInt32(byte)) % 65_521
            high = (high &+ low) % 65_521
        }
        return (high << 16) | low
    }

    /// `value`'s bytes, most significant first.
    private static func bigEndian<Value: FixedWidthInteger>(_ value: Value) -> [UInt8] {
        (0..<(Value.bitWidth / 8)).reversed().map { UInt8(truncatingIfNeeded: value >> ($0 * 8)) }
    }

    /// `value`'s bytes, least significant first.
    private static func littleEndian<Value: FixedWidthInteger>(_ value: Value) -> [UInt8] {
        (0..<(Value.bitWidth / 8)).map { UInt8(truncatingIfNeeded: value >> ($0 * 8)) }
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
