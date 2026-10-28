import FabricMedia
import Foundation
import Testing

/// The picked picture made fit for a profile photo (ES 3.2, R163): bounded to 512 px on its longer side, JPEG without
/// the original's metadata, and below the server's `m.upload.size` when the first encoding is not; a picture no
/// encoding can fit, and a file that is no image, are refused.
@Suite
struct ProfilePhotoRendererTests {
    /// A 2000 × 1000 picture becomes 512 × 256.
    @Test func largePictureIsBoundedToFiveHundredTwelvePixels() throws {
        // Arrange
        let picture = try Self.picture(width: 2_000, height: 1_000)

        // Act
        let rendered = try ProfilePhotoRenderer.render(.data(picture), limit: nil)

        // Assert
        #expect(rendered.width == 512)
        #expect(rendered.height == 256)
        #expect(rendered.contentType == "image/jpeg")
        #expect(Array(rendered.bytes.prefix(3)) == [0xFF, 0xD8, 0xFF])
    }

    /// A noisy picture whose first rendering is larger than the server's limit is rendered again until it fits.
    @Test func oversizedImageIsScaledBelowTheServerLimit() throws {
        // Arrange
        let picture = try Self.picture(width: 1_024, height: 1_024)
        let first = try ProfilePhotoRenderer.render(.data(picture), limit: nil)
        let limit = Int64(first.bytes.count / 4)

        // Act
        let rendered = try ProfilePhotoRenderer.render(.data(picture), limit: limit)

        // Assert
        #expect(Int64(rendered.bytes.count) <= limit)
        #expect(Int64(first.bytes.count) > limit)
        #expect(rendered.width <= 512)
    }

    /// A limit no rendering can meet is `tooLarge`; bytes that are no image are `unreadable`.
    @Test func unfittableAndUnreadablePicturesAreRefused() throws {
        // Arrange
        let picture = try Self.picture(width: 256, height: 256)

        // Act
        let tooLarge = Result { () throws(ProfilePhotoRenderingFailure) in try ProfilePhotoRenderer.render(.data(picture), limit: 10) }
        let unreadable = Result { () throws(ProfilePhotoRenderingFailure) in try ProfilePhotoRenderer.render(.data(Data("text".utf8)), limit: nil) }

        // Assert
        #expect(tooLarge.failure == .tooLarge)
        #expect(unreadable.failure == .unreadable)
    }

    /// A 24-bit BMP of `width` × `height` pixels of deterministic noise, which compresses badly; ImageIO reads it as any
    /// picked picture.
    static func picture(width: Int, height: Int) throws -> Data {
        let rowBytes = (width * 3 + 3) / 4 * 4
        let pixelBytes = rowBytes * height
        var file: [UInt8] = Array("BM".utf8)
        file += Self.little(UInt32(54 + pixelBytes)) + [0, 0, 0, 0] + Self.little(UInt32(54))
        file += Self.little(UInt32(40)) + Self.little(UInt32(width)) + Self.little(UInt32(height)) + [1, 0, 24, 0]
        file += Self.little(UInt32(0)) + Self.little(UInt32(pixelBytes)) + Self.little(UInt32(2_835)) + Self.little(UInt32(2_835))
        file += Self.little(UInt32(0)) + Self.little(UInt32(0))
        var state: UInt32 = 0x9E37_79B9
        for _ in 0..<height {
            var row = [UInt8](repeating: 0, count: rowBytes)
            for index in 0..<(width * 3) {
                state = state &* 1_664_525 &+ 1_013_904_223
                row[index] = UInt8(truncatingIfNeeded: state >> 24)
            }
            file += row
        }
        return Data(file)
    }

    /// `value` as four little-endian bytes.
    static func little(_ value: UInt32) -> [UInt8] {
        [UInt8(truncatingIfNeeded: value), UInt8(truncatingIfNeeded: value >> 8), UInt8(truncatingIfNeeded: value >> 16), UInt8(truncatingIfNeeded: value >> 24)]
    }
}

/// The failure of a result, for comparing typed throws.
extension Result {
    /// The failure, if any.
    var failure: Failure? {
        if case .failure(let failure) = self {
            return failure
        }
        return nil
    }
}
