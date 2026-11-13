import Foundation

/// The tests' own reader of what location a file carries, written without ImageIO and without the app's checker, so a
/// rewrite is never judged only by the library that wrote it: every EXIF block found anywhere in the file (any TIFF
/// header in either byte order) is walked for a GPS IFD with more than its version, and the bytes are searched for the
/// planted values themselves, GPS rationals, XMP GPS properties and place names in UTF-8 and UTF-16, also inside a
/// PNG's compressed text chunks and ImageMagick's hexadecimal raw profiles.
enum LocationReader {
    /// Every trace of a location in `data`, described; empty when it carries none.
    static func traces(in data: Data) -> [String] {
        var found: [String] = []
        for (place, blob) in blobs(of: Array(data)) {
            found += traces(inBlob: blob).map { "\($0) (\(place))" }
        }
        return found
    }

    /// The traces in one run of bytes.
    private static func traces(inBlob bytes: [UInt8]) -> [String] {
        var found: [String] = []
        for header in tiffHeaders(in: bytes) {
            let gps = gpsTags(inTIFFAt: header, of: bytes).filter { $0 != 0 }
            if !gps.isEmpty {
                found.append("EXIF GPS IFD with tags \(gps.sorted())")
            }
        }
        let rationals = [Planted.latitude[2], Planted.longitude[2]]
        for (numerator, denominator) in rationals {
            for pattern in [littleEndian32(numerator) + littleEndian32(denominator), bigEndian32(numerator) + bigEndian32(denominator)]
            where contains(bytes, pattern) {
                found.append("planted GPS rational \(numerator)/\(denominator)")
            }
        }
        for name in ["GPSLatitude", "GPSLongitude", "GPSAltitude", "51,28.68", "13,24.55"] where contains(bytes, Array(name.utf8)) {
            found.append("XMP GPS value \(name)")
        }
        for place in Planted.places {
            let utf16 = Array(place.utf16)
            let encodings: [(String, [UInt8])] = [
                ("UTF-8", Array(place.utf8)), ("UTF-16LE", utf16.flatMap { littleEndian16($0) }), ("UTF-16BE", utf16.flatMap { bigEndian16($0) }),
            ]
            for (encoding, pattern) in encodings where contains(bytes, pattern) {
                found.append("place name \(place) in \(encoding)")
            }
        }
        return found
    }

    /// The file itself, then every PNG text chunk's text, inflated when compressed, and every raw profile hex-decoded.
    private static func blobs(of bytes: [UInt8]) -> [(String, [UInt8])] {
        var blobs: [(String, [UInt8])] = [("file", bytes)]
        guard bytes.starts(with: [0x89, 0x50, 0x4E, 0x47]) else {
            return blobs
        }
        var offset = 8
        while offset + 12 <= bytes.count {
            let length = Int(bigEndian(bytes, offset, 4))
            let kind = String(decoding: bytes[offset + 4..<offset + 8], as: UTF8.self)
            let start = offset + 8
            guard length >= 0, start + length <= bytes.count else {
                break
            }
            let body = Array(bytes[start..<start + length])
            offset = start + length + 4
            guard let keywordEnd = body.firstIndex(of: 0) else {
                continue
            }
            let keyword = String(decoding: body[..<keywordEnd], as: UTF8.self)
            var text: [UInt8]?
            switch kind {
            case "tEXt":
                text = Array(body[(keywordEnd + 1)...])
            case "zTXt":
                text = inflate(Array(body[min(keywordEnd + 2, body.count)...]))
            case "iTXt":
                let compressed = body.count > keywordEnd + 1 && body[keywordEnd + 1] == 1
                var cursor = keywordEnd + 3
                for _ in 0..<2 {
                    cursor = (body[min(cursor, body.count)...].firstIndex(of: 0) ?? body.count) + 1
                }
                let rest = Array(body[min(cursor, body.count)...])
                text = compressed ? inflate(rest) : rest
            default:
                continue
            }
            guard let text else {
                blobs.append(("\(kind) \(keyword) that does not inflate", body))
                continue
            }
            blobs.append(("\(kind) \(keyword)", text))
            if keyword.hasPrefix("Raw profile type") {
                blobs.append(("\(kind) \(keyword), hex-decoded", hexDecoded(text)))
            }
        }
        return blobs
    }

    /// Every offset where a TIFF header ("II*\0" or "MM\0*") starts.
    private static func tiffHeaders(in bytes: [UInt8]) -> [Int] {
        guard bytes.count >= 8 else {
            return []
        }
        return (0...(bytes.count - 8)).filter { index in
            (bytes[index] == 0x49 && bytes[index + 1] == 0x49 && bytes[index + 2] == 0x2A && bytes[index + 3] == 0)
                || (bytes[index] == 0x4D && bytes[index + 1] == 0x4D && bytes[index + 2] == 0 && bytes[index + 3] == 0x2A)
        }
    }

    /// The tags of the GPS IFD of the TIFF structure at `base`, or none.
    private static func gpsTags(inTIFFAt base: Int, of bytes: [UInt8]) -> [UInt16] {
        let little = bytes[base] == 0x49
        func read(_ at: Int, _ count: Int) -> UInt32? {
            guard at >= 0, at + count <= bytes.count else {
                return nil
            }
            return little ? littleEndian(bytes, at, count) : bigEndian(bytes, at, count)
        }
        func entries(of ifd: UInt32) -> [(tag: UInt16, value: UInt32)] {
            let at = base + Int(ifd)
            guard let count = read(at, 2), count < 500 else {
                return []
            }
            return (0..<Int(count)).compactMap { index in
                let entry = at + 2 + index * 12
                guard let tag = read(entry, 2), let value = read(entry + 8, 4) else {
                    return nil
                }
                return (UInt16(tag), value)
            }
        }
        guard let first = read(base + 4, 4) else {
            return []
        }
        var pending = [first]
        var seen = Set<UInt32>()
        var gps: [UInt16] = []
        while let ifd = pending.popLast(), seen.count < 32 {
            guard ifd != 0, seen.insert(ifd).inserted else {
                continue
            }
            for entry in entries(of: ifd) {
                switch entry.tag {
                case 0x8825: gps += entries(of: entry.value).map(\.tag)
                case 0x8769, 0xA005: pending.append(entry.value)
                default: break
                }
            }
            if let count = read(base + Int(ifd), 2), let next = read(base + Int(ifd) + 2 + Int(count) * 12, 4) {
                pending.append(next)
            }
        }
        return gps
    }

    /// `bytes` (a zlib stream) inflated, or nil when they do not inflate.
    private static func inflate(_ bytes: [UInt8]) -> [UInt8]? {
        guard bytes.count > 6 else {
            return nil
        }
        let deflated = Data(bytes[2..<(bytes.count - 4)])
        return (try? (deflated as NSData).decompressed(using: .zlib)).map { Array($0 as Data) }
    }

    /// The bytes of the hexadecimal digits in `text`, after its header lines.
    private static func hexDecoded(_ text: [UInt8]) -> [UInt8] {
        let lines = String(decoding: text, as: UTF8.self).split(separator: "\n")
        let digits = Array(lines.dropFirst(2).joined().utf8)
        return stride(from: 0, to: digits.count - 1, by: 2).compactMap { UInt8(String(decoding: digits[$0...$0 + 1], as: UTF8.self), radix: 16) }
    }

    /// Whether `bytes` contain `pattern`.
    private static func contains(_ bytes: [UInt8], _ pattern: [UInt8]) -> Bool {
        Data(bytes).range(of: Data(pattern)) != nil
    }

    /// A big-endian number of `count` bytes at `at`.
    private static func bigEndian(_ bytes: [UInt8], _ at: Int, _ count: Int) -> UInt32 {
        bytes[at..<at + count].reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
    }

    /// A little-endian number of `count` bytes at `at`.
    private static func littleEndian(_ bytes: [UInt8], _ at: Int, _ count: Int) -> UInt32 {
        bytes[at..<at + count].reversed().reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
    }
}
