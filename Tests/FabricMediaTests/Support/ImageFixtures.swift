import CoreGraphics
import Foundation
import ImageIO

/// Images generated for the tests with CoreGraphics and ImageIO, so no binary fixture is checked in.
enum ImageFixtures {
    /// An opaque image of `width` × `height` pixels in horizontal bands of colour (so JPEG output is not
    /// trivial), built by ImageIO from a generated BMP, which needs no pointer-taking CoreGraphics call.
    static func image(width: Int, height: Int, shade: Int = 0) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(bmp(width: width, height: height, shade: shade) as CFData, nil) else {
            return nil
        }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }

    /// An uncompressed 24-bit BMP of `width` × `height` with 16 bands of colour.
    ///
    /// The 17 distinct pixel rows are built once and each image row is one `Data` append of its band's row, a
    /// memory copy even in a debug build, so a fixture costs a copy per row and never a Swift loop per byte.
    static func bmp(width: Int, height: Int, shade: Int) -> Data {
        let rowBytes = (width * 3 + 3) / 4 * 4
        let header =
            Array("BM".utf8) + littleEndian(UInt32(54 + rowBytes * height)) + littleEndian(0) + littleEndian(54) + littleEndian(40)
            + littleEndian(UInt32(width)) + littleEndian(UInt32(height)) + [1, 0, 24, 0] + littleEndian(0)
            + littleEndian(UInt32(rowBytes * height)) + littleEndian(2_835) + littleEndian(2_835) + littleEndian(0) + littleEndian(0)
        let band = max(height / 16, 1)
        let bandRows = (0..<17).map { index -> Data in
            let level = UInt8(truncatingIfNeeded: index * 16)
            var row = Data(count: rowBytes)
            for column in 0..<width {
                row[column * 3] = 255 &- level
                row[column * 3 + 1] = UInt8(truncatingIfNeeded: shade &* 37)
                row[column * 3 + 2] = level
            }
            return row
        }
        var bytes = Data(capacity: header.count + rowBytes * height)
        bytes.append(contentsOf: header)
        for line in 0..<height {
            bytes.append(bandRows[min(line / band, 16)])
        }
        return bytes
    }

    /// A JPEG of `width` × `height` with the given EXIF orientation, optional GPS coordinates and an optional
    /// EXIF user comment.
    static func jpeg(width: Int, height: Int, orientation: Int = 1, location: FixtureLocation = .none, comment: String? = nil) -> Data {
        var properties: [CFString: Any] = [kCGImagePropertyOrientation: orientation]
        if case .at(let latitude, let longitude) = location {
            properties[kCGImagePropertyGPSDictionary] = [
                kCGImagePropertyGPSLatitude: latitude, kCGImagePropertyGPSLatitudeRef: "N",
                kCGImagePropertyGPSLongitude: longitude, kCGImagePropertyGPSLongitudeRef: "E",
            ]
        }
        if let comment {
            properties[kCGImagePropertyExifDictionary] = [kCGImagePropertyExifUserComment: comment]
        }
        return encode([image(width: width, height: height)].compactMap(\.self), type: "public.jpeg", properties: properties)
    }

    /// A PNG of `width` × `height`.
    static func png(width: Int, height: Int) -> Data {
        encode([image(width: width, height: height)].compactMap(\.self), type: "public.png", properties: [:])
    }

    /// An animated GIF with `frames` frames of `width` × `height`, each shown for 0.1 s.
    static func gif(frames: Int, width: Int, height: Int) -> Data {
        let images = (0..<frames).compactMap { image(width: width, height: height, shade: $0) }
        let frameProperties: [CFString: Any] = [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: 0.1]]
        return encode(images, type: "com.compuserve.gif", properties: frameProperties)
    }

    /// A two-frame APNG, encoded by ImageIO with a 120 ms delay.
    static func apng() -> Data {
        let images = (0..<2).compactMap { image(width: 64, height: 48, shade: $0) }
        let properties: [CFString: Any] = [kCGImagePropertyPNGDictionary: [kCGImagePropertyAPNGDelayTime: 0.12]]
        return encode(images, type: "public.png", properties: properties)
    }

    /// The pixel size an ImageIO source reports for `data`, orientation not applied.
    static func pixelSize(of data: Data) -> FixtureSize? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
            let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
            let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
            let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue
        else {
            return nil
        }
        return FixtureSize(width: width, height: height)
    }

    /// Whether `data` holds a GPS dictionary.
    static func location(in data: Data) -> FixtureLocation {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
            let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
            let gps = properties[kCGImagePropertyGPSDictionary] as? [CFString: Any],
            let latitude = (gps[kCGImagePropertyGPSLatitude] as? NSNumber)?.doubleValue,
            let longitude = (gps[kCGImagePropertyGPSLongitude] as? NSNumber)?.doubleValue
        else {
            return .none
        }
        return .at(latitude: latitude, longitude: longitude)
    }

    /// A black-and-white PNG of `width` × `height` whose pixels are all zero: deflate makes the data tiny,
    /// while the header states a pixel count far beyond the decode cap.
    static func pngBomb(width: Int, height: Int) throws -> Data {
        let raw = Data(count: (width / 8 + 1) * height)
        let deflated = try (raw as NSData).compressed(using: .zlib) as Data
        let adler = UInt32(1) | (UInt32(raw.count % 65_521) << 16)
        let stream = [0x78, 0x01] + [UInt8](deflated) + bigEndian(adler)
        let header = bigEndian(UInt32(width)) + bigEndian(UInt32(height)) + [1, 0, 0, 0, 0]
        return Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A] + chunk("IHDR", header) + chunk("IDAT", stream) + chunk("IEND", []))
    }

    /// A 1 × 1 GIF of `frames` frames of 20 ms each, written by hand (about 23 bytes a frame), so a file of a hundred
    /// thousand frames takes no time to make.
    static func tinyGIF(frames: Int) -> Data {
        var bytes = Array("GIF89a".utf8) + [1, 0, 1, 0, 0x80, 0, 0, 0, 0, 0, 255, 255, 255]
        bytes += [0x21, 0xFF, 0x0B] + Array("NETSCAPE2.0".utf8) + [3, 1, 0, 0, 0]
        let frame: [UInt8] = [0x21, 0xF9, 4, 0, 2, 0, 0, 0, 0x2C, 0, 0, 0, 0, 1, 0, 1, 0, 0, 2, 2, 0x44, 0x01, 0]
        bytes.reserveCapacity(bytes.count + frame.count * frames + 1)
        for _ in 0..<frames {
            bytes += frame
        }
        return Data(bytes + [0x3B])
    }

    /// A one-page PDF of a 14,400-point square page with a red square on it, written by hand: ImageIO decodes it, and its
    /// properties state no pixel size.
    static func pdf() -> Data {
        let content = "1 0 0 rg 0 0 100 100 re f"
        let objects = [
            "<< /Type /Catalog /Pages 2 0 R >>",
            "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 14400 14400] /Contents 4 0 R >>",
            "<< /Length \(content.utf8.count) >>\nstream\n\(content)\nendstream",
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
            text += String(repeating: "0", count: 10 - digits.count) + digits + " 00000 n \n"
        }
        text += "trailer\n<< /Size \(objects.count + 1) /Root 1 0 R >>\nstartxref\n\(table)\n%%EOF\n"
        return Data(text.utf8)
    }

    /// Encodes `images` as one file of `type`.
    private static func encode(_ images: [CGImage], type: String, properties: [CFString: Any]) -> Data {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data as CFMutableData, type as CFString, images.count, nil) else {
            return Data()
        }
        images.forEach { CGImageDestinationAddImage(destination, $0, properties as CFDictionary) }
        return CGImageDestinationFinalize(destination) ? data as Data : Data()
    }

    /// A PNG chunk with its CRC.
    private static func chunk(_ type: String, _ payload: [UInt8]) -> [UInt8] {
        let typed = Array(type.utf8) + payload
        return bigEndian(UInt32(payload.count)) + typed + bigEndian(crc32(typed))
    }

    /// Four little-endian bytes.
    private static func littleEndian(_ value: UInt32) -> [UInt8] {
        [0, 8, 16, 24].map { UInt8(truncatingIfNeeded: value >> $0) }
    }

    /// Four big-endian bytes.
    private static func bigEndian(_ value: UInt32) -> [UInt8] {
        [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: value >> $0) }
    }

    /// The CRC-32 PNG uses.
    private static func crc32(_ bytes: [UInt8]) -> UInt32 {
        ~bytes.reduce(UInt32.max) { crc, byte in
            (0..<8).reduce(crc ^ UInt32(byte)) { value, _ in value & 1 == 1 ? (value >> 1) ^ 0xEDB8_8320 : value >> 1 }
        }
    }
}

/// GPS coordinates of a fixture.
enum FixtureLocation: Equatable {
    /// None.
    case none
    /// Latitude and longitude in degrees.
    case at(latitude: Double, longitude: Double)
}

/// A fixture's pixel size.
struct FixtureSize: Equatable {
    /// Width.
    let width: Int
    /// Height.
    let height: Int
}
