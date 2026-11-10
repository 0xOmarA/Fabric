import Foundation
import ImageIO

/// The kit's file corpus (agent access 17.3, 17.4's `.file` role): each file made with ImageIO from a generated bitmap
/// when a case first names it, so no binary fixture is checked in.
enum KitFileCorpus {
    /// The bytes of `file`.
    static func bytes(of file: WorldFile) throws -> Data {
        switch file {
        case .jpeg:
            guard let data = jpeg(width: 64, height: 48, latitude: 51.5007, longitude: 0.1246) else {
                throw KitFileCorpusFailure.notEncoded(file)
            }
            return data
        }
    }

    /// Whether `data` holds a GPS dictionary.
    static func hasLocation(_ data: Data) -> Bool {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
            let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        else {
            return false
        }
        return properties[kCGImagePropertyGPSDictionary] != nil
    }

    /// A JPEG of `width` × `height` carrying the GPS position given.
    private static func jpeg(width: Int, height: Int, latitude: Double, longitude: Double) -> Data? {
        guard let source = CGImageSourceCreateWithData(bitmap(width: width, height: height) as CFData, nil),
            let image = CGImageSourceCreateImageAtIndex(source, 0, nil)
        else {
            return nil
        }
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data as CFMutableData, "public.jpeg" as CFString, 1, nil) else {
            return nil
        }
        let properties: [CFString: Any] = [
            kCGImagePropertyGPSDictionary: [
                kCGImagePropertyGPSLatitude: latitude, kCGImagePropertyGPSLatitudeRef: "N",
                kCGImagePropertyGPSLongitude: longitude, kCGImagePropertyGPSLongitudeRef: "W",
            ]
        ]
        CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        return CGImageDestinationFinalize(destination) ? data as Data : nil
    }

    /// An uncompressed 24-bit BMP of `width` × `height` in bands of colour.
    private static func bitmap(width: Int, height: Int) -> Data {
        let rowBytes = (width * 3 + 3) / 4 * 4
        var data = Data(
            Array("BM".utf8) + littleEndian(54 + rowBytes * height) + littleEndian(0) + littleEndian(54) + littleEndian(40) + littleEndian(width)
                + littleEndian(height) + [1, 0, 24, 0] + littleEndian(0) + littleEndian(rowBytes * height) + littleEndian(2_835)
                + littleEndian(2_835) + littleEndian(0) + littleEndian(0))
        for line in 0..<height {
            let level = UInt8(truncatingIfNeeded: line * 255 / max(height, 1))
            var row = Data(repeating: level, count: width * 3)
            row.append(Data(count: rowBytes - width * 3))
            data.append(row)
        }
        return data
    }

    /// Four little-endian bytes of `value`.
    private static func littleEndian(_ value: Int) -> [UInt8] {
        [0, 8, 16, 24].map { UInt8(truncatingIfNeeded: value >> $0) }
    }
}

/// Why a corpus file could not be made.
enum KitFileCorpusFailure: Error, Equatable {
    /// ImageIO did not encode it.
    case notEncoded(WorldFile)
}
