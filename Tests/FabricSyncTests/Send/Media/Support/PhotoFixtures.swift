import CoreGraphics
import Foundation
import ImageIO

/// Photos generated for the attachment preparation tests with ImageIO, so no binary fixture is checked in (the subset of
/// FabricMediaTests' `ImageFixtures` the preparer's tests use, with HEIC added).
enum PhotoFixtures {
    /// An opaque image of `width` × `height` pixels in horizontal bands of colour (so JPEG output is not
    /// trivial), built by ImageIO from a generated BMP, which needs no pointer-taking CoreGraphics call.
    static func image(width: Int, height: Int, shade: Int = 0) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(bmp(width: width, height: height, shade: shade) as CFData, nil) else {
            return nil
        }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }

    /// An uncompressed 24-bit BMP of `width` × `height` with 16 bands of colour, assembled by appending whole rows to
    /// `Data`, so a 12-megapixel image takes milliseconds even in a debug build.
    static func bmp(width: Int, height: Int, shade: Int) -> Data {
        let rowBytes = (width * 3 + 3) / 4 * 4
        let header =
            Array("BM".utf8) + littleEndian(UInt32(54 + rowBytes * height)) + littleEndian(0) + littleEndian(54) + littleEndian(40)
            + littleEndian(UInt32(width)) + littleEndian(UInt32(height)) + [1, 0, 24, 0] + littleEndian(0)
            + littleEndian(UInt32(rowBytes * height)) + littleEndian(2_835) + littleEndian(2_835) + littleEndian(0) + littleEndian(0)
        let band = max(height / 16, 1)
        let bandRows = (0..<17).map { index -> Data in
            let level = UInt8(truncatingIfNeeded: index * 16)
            var row = Data(capacity: rowBytes)
            let pixel = Data([255 &- level, UInt8(truncatingIfNeeded: shade &* 37), level])
            var filled = pixel
            while filled.count < width * 3 {
                filled.append(filled.prefix(min(filled.count, width * 3 - filled.count)))
            }
            row.append(filled)
            row.append(Data(count: rowBytes - width * 3))
            return row
        }
        var data = Data(header)
        data.reserveCapacity(header.count + rowBytes * height)
        for line in 0..<height {
            data.append(bandRows[min(line / band, 16)])
        }
        return data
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

    /// A PNG of `width` × `height` with optional GPS coordinates.
    static func png(width: Int, height: Int, location: FixtureLocation = .none) -> Data {
        encode([image(width: width, height: height)].compactMap(\.self), type: "public.png", properties: gps(location))
    }

    /// A HEIC of `width` × `height` with optional GPS coordinates.
    static func heic(width: Int, height: Int, location: FixtureLocation = .none) -> Data {
        encode([image(width: width, height: height)].compactMap(\.self), type: "public.heic", properties: gps(location))
    }

    /// The GPS dictionary of `location` as image properties.
    private static func gps(_ location: FixtureLocation) -> [CFString: Any] {
        guard case .at(let latitude, let longitude) = location else {
            return [:]
        }
        return [
            kCGImagePropertyGPSDictionary: [
                kCGImagePropertyGPSLatitude: latitude, kCGImagePropertyGPSLatitudeRef: "N",
                kCGImagePropertyGPSLongitude: longitude, kCGImagePropertyGPSLongitudeRef: "E",
            ]
        ]
    }

    /// An animated GIF with `frames` frames of `width` × `height`, each shown for 0.1 s.
    static func gif(frames: Int, width: Int, height: Int) -> Data {
        let images = (0..<frames).compactMap { image(width: width, height: height, shade: $0) }
        let frameProperties: [CFString: Any] = [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: 0.1]]
        return encode(images, type: "com.compuserve.gif", properties: frameProperties)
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

    /// Encodes `images` as one file of `type`.
    private static func encode(_ images: [CGImage], type: String, properties: [CFString: Any]) -> Data {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data as CFMutableData, type as CFString, images.count, nil) else {
            return Data()
        }
        images.forEach { CGImageDestinationAddImage(destination, $0, properties as CFDictionary) }
        return CGImageDestinationFinalize(destination) ? data as Data : Data()
    }

    /// Four little-endian bytes.
    private static func littleEndian(_ value: UInt32) -> [UInt8] {
        [0, 8, 16, 24].map { UInt8(truncatingIfNeeded: value >> $0) }
    }

}

/// GPS coordinates of a fixture.
enum FixtureLocation: Equatable, Sendable {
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
