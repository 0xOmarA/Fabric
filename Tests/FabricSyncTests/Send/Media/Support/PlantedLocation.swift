import CoreGraphics
import Foundation
import ImageIO

/// The location planted in the location fixtures: 51°28'40.87" N, 13°24'33.13" E, 432.1 m, and a place named three
/// ways. The rationals and the names are distinctive, so a copy of them anywhere in a file is found by
/// `LocationReader` whatever structure carries it.
enum Planted {
    /// The latitude as EXIF writes it: degrees, minutes, seconds.
    static let latitude: [(UInt32, UInt32)] = [(51, 1), (28, 1), (4_087, 100)]
    /// The longitude as EXIF writes it.
    static let longitude: [(UInt32, UInt32)] = [(13, 1), (24, 1), (3_313, 100)]
    /// The altitude in metres.
    static let altitude: (UInt32, UInt32) = (4_321, 10)
    /// The latitude in degrees, for ImageIO's GPS dictionary.
    static let latitudeDegrees = 51.0 + 28.0 / 60 + 40.87 / 3_600
    /// The longitude in degrees.
    static let longitudeDegrees = 13.0 + 24.0 / 60 + 33.13 / 3_600
    /// The city.
    static let city = "Klein Fabrikstadt"
    /// The sublocation.
    static let sublocation = "Am Alten Fabrikufer"
    /// The country.
    static let country = "Acceptancia"
    /// The camera maker, which is not a location and stays.
    static let make = "AcceptanceCam"
    /// Every place name.
    static let places = [city, sublocation, country]
}

/// Picture files with a planted location, built byte by byte here (ImageIO only for HEIC and AVIF, which cannot be
/// written by hand), the way the C3 row builds its PNG and JPEG: an EXIF block with a GPS IFD, an XMP packet naming
/// GPS and the place, and IPTC-IIM naming the place, in each container's own place for them.
enum LocationFixtures {
    // MARK: EXIF, XMP and IPTC

    /// A little-endian TIFF-structured EXIF block: Make, Orientation `orientation`, an Exif IFD with DateTimeOriginal
    /// (and `makerNote`, when given) and, when `location`, a GPS IFD with the planted position and altitude.
    static func exif(orientation: UInt16 = 1, location: Bool = true, makerNote: [UInt8]? = nil) -> [UInt8] {
        var tiff = TIFFBuilder()
        let gps = location ? tiff.appendIFD(gpsEntries) : nil
        var exifEntries = [TIFFEntry.ascii(0x9003, "2026:11:12 21:30:00")]
        if let makerNote {
            exifEntries.append(.undefined(0x927C, makerNote))
        }
        let exif = tiff.appendIFD(exifEntries)
        var first = [
            TIFFEntry.ascii(0x010F, Planted.make), .ascii(0x0110, "Location Model 7"), .shorts(0x0112, [orientation]),
            .longs(0x8769, [exif]),
        ]
        if let gps {
            first.append(.longs(0x8825, [gps]))
        }
        tiff.setFirstIFD(tiff.appendIFD(first))
        return tiff.bytes
    }

    /// The GPS IFD's entries: version 2.3, the planted latitude, longitude and altitude.
    static let gpsEntries: [TIFFEntry] = [
        .bytes(0x0000, [2, 3, 0, 0]), .ascii(0x0001, "N"), .rationals(0x0002, Planted.latitude), .ascii(0x0003, "E"),
        .rationals(0x0004, Planted.longitude), .bytes(0x0005, [0]), .rationals(0x0006, [Planted.altitude]),
    ]

    /// An XMP packet naming GPS and the place: exif:GPSLatitude and exif:GPSLongitude, photoshop:City and
    /// photoshop:Country, Iptc4xmpCore:Location.
    static let xmp = Array(
        ("<?xpacket begin=\"\u{FEFF}\" id=\"W5M0MpCehiHzreSzNTczkc9d\"?><x:xmpmeta xmlns:x=\"adobe:ns:meta/\">"
            + "<rdf:RDF xmlns:rdf=\"http://www.w3.org/1999/02/22-rdf-syntax-ns#\"><rdf:Description rdf:about=\"\" "
            + "xmlns:exif=\"http://ns.adobe.com/exif/1.0/\" xmlns:photoshop=\"http://ns.adobe.com/photoshop/1.0/\" "
            + "xmlns:Iptc4xmpCore=\"http://iptc.org/std/Iptc4xmpCore/1.0/xmlns/\" "
            + "exif:GPSLatitude=\"51,28.681167N\" exif:GPSLongitude=\"13,24.552167E\" "
            + "photoshop:City=\"\(Planted.city)\" photoshop:Country=\"\(Planted.country)\" "
            + "Iptc4xmpCore:Location=\"\(Planted.sublocation)\"/></rdf:RDF></x:xmpmeta><?xpacket end=\"w\"?>").utf8)

    /// IPTC-IIM naming the place: UTF-8, then city (2:90), sublocation (2:92) and country (2:101).
    static let iim: [UInt8] = {
        func dataset(_ record: UInt8, _ number: UInt8, _ value: [UInt8]) -> [UInt8] {
            [0x1C, record, number] + bigEndian16(UInt16(value.count)) + value
        }
        return dataset(1, 90, [0x1B, 0x25, 0x47]) + dataset(2, 90, Array(Planted.city.utf8))
            + dataset(2, 92, Array(Planted.sublocation.utf8)) + dataset(2, 101, Array(Planted.country.utf8))
    }()

    /// A Photoshop image resource block holding `iim` (resource 0x0404), as editors write it in a JPEG's APP13.
    static var photoshopResources: [UInt8] {
        Array("8BIM".utf8) + [0x04, 0x04, 0, 0] + bigEndian32(UInt32(iim.count)) + iim + (iim.count % 2 == 1 ? [0] : [])
    }

    /// A maker note as some cameras write one, holding a place name in its own format.
    static let placeMakerNote = Array("Panasonic\0\0\0".utf8) + [1, 0] + Array("City:\(Planted.city)\0".utf8)

    // MARK: Containers

    /// A PNG of `width` × `height` RGB pixels depending on `seed`, with `chunks` placed before the image data.
    static func png(width: Int = 64, height: Int = 48, seed: UInt8 = 0, chunks: [PNGChunk]) -> Data {
        var data = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        data.append(pngChunk("IHDR", bigEndian32(UInt32(width)) + bigEndian32(UInt32(height)) + [8, 2, 0, 0, 0]))
        for chunk in chunks {
            data.append(pngChunk(chunk.kind, chunk.data))
        }
        data.append(pngChunk("IDAT", zlibStored(rgbRows(width: width, height: height, seed: seed))))
        data.append(pngChunk("IEND", []))
        return data
    }

    /// A two-frame animated PNG with `chunks` before the first frame.
    static func apng(width: Int = 32, height: Int = 24, chunks: [PNGChunk]) -> Data {
        var data = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        data.append(pngChunk("IHDR", bigEndian32(UInt32(width)) + bigEndian32(UInt32(height)) + [8, 2, 0, 0, 0]))
        data.append(pngChunk("acTL", bigEndian32(2) + bigEndian32(0)))
        for chunk in chunks {
            data.append(pngChunk(chunk.kind, chunk.data))
        }
        func control(_ sequence: UInt32) -> [UInt8] {
            bigEndian32(sequence) + bigEndian32(UInt32(width)) + bigEndian32(UInt32(height)) + bigEndian32(0) + bigEndian32(0)
                + bigEndian16(1) + bigEndian16(10) + [0, 0]
        }
        data.append(pngChunk("fcTL", control(0)))
        data.append(pngChunk("IDAT", zlibStored(rgbRows(width: width, height: height, seed: 0))))
        data.append(pngChunk("fcTL", control(1)))
        data.append(pngChunk("fdAT", bigEndian32(2) + zlibStored(rgbRows(width: width, height: height, seed: 90))))
        data.append(pngChunk("IEND", []))
        return data
    }

    /// The text chunk ImageMagick writes an EXIF block into: "Raw profile type exif", hexadecimal, zlib-compressed.
    static func rawProfileChunk(_ exif: [UInt8]) -> PNGChunk {
        let payload = Array("Exif\0\0".utf8) + exif
        var text = "\nexif\n\(String(repeating: " ", count: max(0, 8 - String(payload.count).count)))\(payload.count)\n"
        for line in stride(from: 0, to: payload.count, by: 36) {
            text += payload[line..<min(line + 36, payload.count)].map { ($0 < 16 ? "0" : "") + String($0, radix: 16) }.joined() + "\n"
        }
        return PNGChunk(kind: "zTXt", data: Array("Raw profile type exif".utf8) + [0, 0] + zlibStored(Array(text.utf8)))
    }

    /// An iTXt chunk holding `xmp`, uncompressed or zlib-compressed.
    static func xmpChunk(_ xmp: [UInt8], compressed: Bool) -> PNGChunk {
        PNGChunk(
            kind: "iTXt", data: Array("XML:com.adobe.xmp".utf8) + [0, compressed ? 1 : 0, 0, 0, 0] + (compressed ? zlibStored(xmp) : xmp))
    }

    /// A baseline greyscale JPEG of `width` × `height` (multiples of 8) written without an image library, each 8 × 8
    /// block one flat grey coded by its DC coefficient alone, with `exif` in APP1 Exif, `xmp` in APP1 XMP and
    /// `resources` in APP13, each when given.
    static func jpeg(width: Int = 64, height: Int = 48, exif: [UInt8]? = nil, xmp: [UInt8]? = nil, resources: [UInt8]? = nil) -> Data {
        func segment(_ marker: UInt8, _ body: [UInt8]) -> [UInt8] {
            [0xFF, marker] + bigEndian16(UInt16(body.count + 2)) + body
        }
        let dcBits: [UInt8] = [0, 1, 5, 1, 1, 1, 1, 1, 1, 0, 0, 0, 0, 0, 0, 0]
        var codes: [(UInt32, Int)] = []
        var code: UInt32 = 0
        for (index, count) in dcBits.enumerated() {
            for _ in 0..<count {
                codes.append((code, index + 1))
                code += 1
            }
            code <<= 1
        }
        var bits: [UInt8] = []
        func put(_ value: UInt32, _ length: Int) {
            for index in 0..<length {
                bits.append(UInt8((value >> UInt32(length - 1 - index)) & 1))
            }
        }
        var previous = 0
        for blockY in 0..<(height / 8) {
            for blockX in 0..<(width / 8) {
                let grey = (blockX * 3 + blockY * 5 + ((blockX * blockY) ^ 7)) % 200 + 28
                let dc = 8 * (grey - 128)
                let difference = dc - previous
                previous = dc
                let size = difference == 0 ? 0 : (Int.bitWidth - abs(difference).leadingZeroBitCount)
                put(codes[size].0, codes[size].1)
                if size > 0 {
                    put(UInt32(difference > 0 ? difference : difference + (1 << size) - 1), size)
                }
                put(0, 1)
            }
        }
        while bits.count % 8 != 0 {
            bits.append(1)
        }
        var scan: [UInt8] = []
        for start in stride(from: 0, to: bits.count, by: 8) {
            let byte = bits[start..<start + 8].reduce(UInt8(0)) { $0 << 1 | $1 }
            scan.append(byte)
            if byte == 0xFF {
                scan.append(0)
            }
        }
        var bytes: [UInt8] = [0xFF, 0xD8]
        if let exif {
            bytes += segment(0xE1, Array("Exif\0\0".utf8) + exif)
        }
        if let xmp {
            bytes += segment(0xE1, Array("http://ns.adobe.com/xap/1.0/\0".utf8) + xmp)
        }
        if let resources {
            bytes += segment(0xED, Array("Photoshop 3.0\0".utf8) + resources)
        }
        bytes += segment(0xDB, [0] + [UInt8](repeating: 1, count: 64))
        bytes += segment(0xC0, [8] + bigEndian16(UInt16(height)) + bigEndian16(UInt16(width)) + [1, 1, 0x11, 0])
        bytes += segment(0xC4, [0x00] + dcBits + Array(0..<12))
        bytes += segment(0xC4, [0x10, 1] + [UInt8](repeating: 0, count: 15) + [0])
        bytes += segment(0xDA, [1, 1, 0x00, 0, 63, 0]) + scan + [0xFF, 0xD9]
        return Data(bytes)
    }

    /// An 8 × 8 GIF of `frames` frames carrying `xmp` in its XMP application extension.
    static func gif(frames: Int, xmp: [UInt8]) -> Data {
        var bytes = Array("GIF89a".utf8) + littleEndian16(8) + littleEndian16(8) + [0x80, 0, 0] + [0, 0, 0, 255, 255, 255]
        if frames > 1 {
            bytes += [0x21, 0xFF, 0x0B] + Array("NETSCAPE2.0".utf8) + [3, 1, 0, 0, 0]
        }
        bytes += [0x21, 0xFF, 0x0B] + Array("XMP DataXMP".utf8) + xmp + [1] + (0...255).reversed().map { UInt8($0) } + [0]
        for frame in 0..<frames {
            bytes += [0x21, 0xF9, 4, 0] + littleEndian16(10) + [0, 0]
            bytes += [0x2C] + littleEndian16(0) + littleEndian16(0) + littleEndian16(8) + littleEndian16(8) + [0]
            bytes += [2] + subBlocks(gifPixels(count: 64, index: UInt8(frame % 2))) + [0]
        }
        bytes += [0x3B]
        return Data(bytes)
    }

    /// A 1 × 1 lossless WebP of `frames` frames (one: a still picture) with `exif` and `xmp` in its EXIF and XMP chunks.
    static func webp(frames: Int, exif: [UInt8], xmp: [UInt8]) -> Data {
        let bitstream: [UInt8] = [0x2F, 0, 0, 0, 0x10, 0x07, 0x10, 0x11, 0x11, 0x88, 0x88, 0xFE, 0x07]
        let still = riffChunk("VP8L", bitstream)
        var flags: UInt8 = 0x10 | 0x08 | 0x04
        var body = Array("WEBP".utf8)
        if frames > 1 {
            flags |= 0x02
        }
        body += riffChunk("VP8X", [flags, 0, 0, 0] + [0, 0, 0] + [0, 0, 0])
        if frames > 1 {
            body += riffChunk("ANIM", [0, 0, 0, 0] + littleEndian16(0))
            for _ in 0..<frames {
                body += riffChunk("ANMF", [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0] + [100, 0, 0] + [0] + still)
            }
        } else {
            body += still
        }
        body += riffChunk("EXIF", exif) + riffChunk("XMP ", xmp)
        return Data(Array("RIFF".utf8) + littleEndian32(UInt32(body.count)) + body)
    }

    /// An uncompressed 8 × 8 RGB TIFF of `pages` pages; the first carries the planted EXIF and GPS IFDs, the place in
    /// IPTC-IIM (tag 33723) and `xmp` (tag 700).
    static func tiff(pages: Int, xmp: [UInt8]) -> Data {
        var tiff = TIFFBuilder()
        let pixels = rgbRows(width: 8, height: 8, seed: 3, filtered: false)
        var next: UInt32 = 0
        for page in (0..<pages).reversed() {
            let strip = tiff.append(pixels)
            var entries: [TIFFEntry] = [
                .shorts(0x0100, [8]), .shorts(0x0101, [8]), .shorts(0x0102, [8, 8, 8]), .shorts(0x0103, [1]), .shorts(0x0106, [2]),
                .longs(0x0111, [strip]), .shorts(0x0115, [3]), .shorts(0x0116, [8]), .longs(0x0117, [UInt32(pixels.count)]),
                .shorts(0x011C, [1]),
            ]
            if page == 0 {
                let gps = tiff.appendIFD(gpsEntries)
                let exif = tiff.appendIFD([.ascii(0x9003, "2026:11:12 21:30:00")])
                entries += [
                    .ascii(0x010F, Planted.make), .shorts(0x0112, [1]), .undefined(0x02BC, xmp), .undefined(0x83BB, iim),
                    .longs(0x8769, [exif]), .longs(0x8825, [gps]),
                ]
            }
            next = tiff.appendIFD(entries, next: next)
        }
        tiff.setFirstIFD(next)
        return Data(tiff.bytes)
    }

    /// A picture of `type` written by ImageIO with the planted position (as degrees) and place (as IPTC, which ImageIO
    /// writes into XMP for these formats): how HEIC, HEICS and AVIF fixtures are made, a format no test can write by
    /// hand. `frames` above one makes an image sequence.
    static func imageIO(type: String, frames: Int = 1, orientation: Int = 1) -> Data {
        let properties: [CFString: Any] = [
            kCGImagePropertyOrientation: orientation,
            kCGImagePropertyGPSDictionary: [
                kCGImagePropertyGPSLatitude: Planted.latitudeDegrees, kCGImagePropertyGPSLatitudeRef: "N",
                kCGImagePropertyGPSLongitude: Planted.longitudeDegrees, kCGImagePropertyGPSLongitudeRef: "E",
                kCGImagePropertyGPSAltitude: 432.1,
            ],
            kCGImagePropertyIPTCDictionary: [
                kCGImagePropertyIPTCCity: Planted.city, kCGImagePropertyIPTCSubLocation: Planted.sublocation,
                kCGImagePropertyIPTCCountryPrimaryLocationName: Planted.country,
            ],
            kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFMake: Planted.make],
            kCGImagePropertyHEICSDictionary: [kCGImagePropertyHEICSDelayTime: 0.1],
        ]
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data as CFMutableData, type as CFString, frames, nil) else {
            return Data()
        }
        for frame in 0..<frames {
            guard let image = PhotoFixtures.image(width: 64, height: 48, shade: frame) else {
                return Data()
            }
            CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        }
        return CGImageDestinationFinalize(destination) ? data as Data : Data()
    }

    // MARK: Byte helpers

    /// RGB rows of `width` × `height` pixels depending on `seed`, each led by PNG's filter byte 0 when `filtered`.
    static func rgbRows(width: Int, height: Int, seed: UInt8, filtered: Bool = true) -> [UInt8] {
        var rows: [UInt8] = []
        rows.reserveCapacity((width * 3 + 1) * height)
        for y in 0..<height {
            if filtered {
                rows.append(0)
            }
            for x in 0..<width {
                rows += [UInt8(truncatingIfNeeded: x * 7 &+ Int(seed)), UInt8(truncatingIfNeeded: y * 5), UInt8(truncatingIfNeeded: x ^ y)]
            }
        }
        return rows
    }

    /// A PNG chunk with its length and CRC.
    static func pngChunk(_ kind: String, _ data: [UInt8]) -> Data {
        let typed = Array(kind.utf8) + data
        return Data(bigEndian32(UInt32(data.count)) + typed + bigEndian32(crc32(typed)))
    }

    /// A RIFF chunk, padded to an even length.
    static func riffChunk(_ kind: String, _ data: [UInt8]) -> [UInt8] {
        Array(kind.utf8) + littleEndian32(UInt32(data.count)) + data + (data.count % 2 == 1 ? [0] : [])
    }

    /// `bytes` as a zlib stream of stored (uncompressed) deflate blocks, valid wherever zlib data is.
    static func zlibStored(_ bytes: [UInt8]) -> [UInt8] {
        var out: [UInt8] = [0x78, 0x01]
        var start = 0
        repeat {
            let end = min(start + 65_535, bytes.count)
            let length = UInt16(end - start)
            out += [end == bytes.count ? 1 : 0] + littleEndian16(length) + littleEndian16(~length) + bytes[start..<end]
            start = end
        } while start < bytes.count
        var a: UInt32 = 1
        var b: UInt32 = 0
        for byte in bytes {
            a = (a + UInt32(byte)) % 65_521
            b = (b + a) % 65_521
        }
        return out + bigEndian32(b << 16 | a)
    }

    /// LZW codes for `count` pixels of colour `index` at minimum code size 2, a clear code before each so the code size
    /// stays 3 bits.
    private static func gifPixels(count: Int, index: UInt8) -> [UInt8] {
        var codes: [UInt32] = []
        for _ in 0..<count {
            codes += [4, UInt32(index)]
        }
        codes.append(5)
        var out: [UInt8] = []
        var accumulator: UInt32 = 0
        var filled = 0
        for code in codes {
            accumulator |= code << UInt32(filled)
            filled += 3
            while filled >= 8 {
                out.append(UInt8(accumulator & 0xFF))
                accumulator >>= 8
                filled -= 8
            }
        }
        if filled > 0 {
            out.append(UInt8(accumulator & 0xFF))
        }
        return out
    }

    /// `data` cut into GIF sub-blocks of at most 255 bytes.
    private static func subBlocks(_ data: [UInt8]) -> [UInt8] {
        stride(from: 0, to: data.count, by: 255).flatMap { start -> [UInt8] in
            let end = min(start + 255, data.count)
            return [UInt8(end - start)] + data[start..<end]
        }
    }

    /// The CRC-32 PNG and zlib use.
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
}

/// A PNG chunk to place before the image data.
struct PNGChunk {
    /// Its four-letter type.
    let kind: String
    /// Its data.
    let data: [UInt8]

    /// An `eXIf` chunk holding `exif`.
    static func exif(_ exif: [UInt8]) -> PNGChunk {
        PNGChunk(kind: "eXIf", data: exif)
    }
}

/// One entry of a little-endian TIFF IFD.
enum TIFFEntry {
    /// BYTE values.
    case bytes(UInt16, [UInt8])
    /// An ASCII string, NUL added.
    case ascii(UInt16, String)
    /// SHORT values.
    case shorts(UInt16, [UInt16])
    /// LONG values.
    case longs(UInt16, [UInt32])
    /// RATIONAL values.
    case rationals(UInt16, [(UInt32, UInt32)])
    /// UNDEFINED bytes.
    case undefined(UInt16, [UInt8])

    /// The tag, type, count and value bytes.
    var field: (tag: UInt16, type: UInt16, count: UInt32, value: [UInt8]) {
        switch self {
        case .bytes(let tag, let values): (tag, 1, UInt32(values.count), values)
        case .ascii(let tag, let text): (tag, 2, UInt32(text.utf8.count + 1), Array(text.utf8) + [0])
        case .shorts(let tag, let values): (tag, 3, UInt32(values.count), values.flatMap(littleEndian16))
        case .longs(let tag, let values): (tag, 4, UInt32(values.count), values.flatMap(littleEndian32))
        case .rationals(let tag, let values): (tag, 5, UInt32(values.count), values.flatMap { littleEndian32($0.0) + littleEndian32($0.1) })
        case .undefined(let tag, let values): (tag, 7, UInt32(values.count), values)
        }
    }
}

/// Lays out a little-endian TIFF structure: blobs and IFDs appended in order, the first IFD's offset set last, so an IFD
/// can point at IFDs written before it.
struct TIFFBuilder {
    /// The bytes so far; offsets are from the start.
    private(set) var bytes: [UInt8] = Array("II*\0".utf8) + [0, 0, 0, 0]

    /// Appends `blob` at an even offset and returns that offset.
    mutating func append(_ blob: [UInt8]) -> UInt32 {
        if bytes.count % 2 == 1 {
            bytes.append(0)
        }
        let offset = UInt32(bytes.count)
        bytes += blob
        return offset
    }

    /// Appends an IFD of `entries` (sorted by tag), its values longer than four bytes right after it, and returns its
    /// offset.
    mutating func appendIFD(_ entries: [TIFFEntry], next: UInt32 = 0) -> UInt32 {
        if bytes.count % 2 == 1 {
            bytes.append(0)
        }
        let start = bytes.count
        let fields = entries.map(\.field).sorted { $0.tag < $1.tag }
        var overflowAt = start + 2 + 12 * fields.count + 4
        var head = littleEndian16(UInt16(fields.count))
        var tail: [UInt8] = []
        for field in fields {
            head += littleEndian16(field.tag) + littleEndian16(field.type) + littleEndian32(field.count)
            if field.value.count <= 4 {
                head += field.value + [UInt8](repeating: 0, count: 4 - field.value.count)
            } else {
                head += littleEndian32(UInt32(overflowAt))
                let padded = field.value + (field.value.count % 2 == 1 ? [0] : [])
                tail += padded
                overflowAt += padded.count
            }
        }
        bytes += head + littleEndian32(next) + tail
        return UInt32(start)
    }

    /// Points the header at the IFD at `offset`.
    mutating func setFirstIFD(_ offset: UInt32) {
        bytes.replaceSubrange(4..<8, with: littleEndian32(offset))
    }
}

/// Two little-endian bytes.
func littleEndian16(_ value: UInt16) -> [UInt8] { [UInt8(value & 0xFF), UInt8(value >> 8)] }
/// Four little-endian bytes.
func littleEndian32(_ value: UInt32) -> [UInt8] { [0, 8, 16, 24].map { UInt8(truncatingIfNeeded: value >> $0) } }
/// Two big-endian bytes.
func bigEndian16(_ value: UInt16) -> [UInt8] { [UInt8(value >> 8), UInt8(value & 0xFF)] }
/// Four big-endian bytes.
func bigEndian32(_ value: UInt32) -> [UInt8] { [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: value >> $0) } }
