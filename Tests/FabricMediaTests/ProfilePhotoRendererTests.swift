import CoreGraphics
import FabricMedia
import Foundation
import Testing

/// The picked picture made fit for a profile photo (ES 3.2, R163): bounded to 512 px on its longer side, JPEG without
/// the original's metadata, and below the server's `m.upload.size` when the first encoding is not; a picture no
/// encoding can fit, and a file that is no image, are refused.
@Suite
struct ProfilePhotoRendererTests {
    /// A plain 1024 × 512 picture becomes 512 × 256.
    @Test func largePictureIsBoundedToFiveHundredTwelvePixels() throws {
        // Arrange
        let picture = Self.plainPicture(width: 1_024, height: 512)

        // Act
        let rendered = try ProfilePhotoRenderer.render(.data(picture), limit: nil)

        // Assert
        #expect(rendered.width == 512)
        #expect(rendered.height == 256)
        #expect(rendered.contentType == "image/jpeg")
        #expect(Array(rendered.bytes.prefix(3)) == [0xFF, 0xD8, 0xFF])
    }

    /// The Photo sheet's square is what the photo keeps: the left half of a 1024 × 512 picture becomes a 512 × 512
    /// photo, and the whole picture's preview keeps its proportions.
    @Test func croppedPictureKeepsTheSquareBehindTheCircle() throws {
        // Arrange
        let picture = Self.plainPicture(width: 1_024, height: 512)
        let leftHalf = ProfilePhotoCrop(x: 0, y: 0, width: 0.5, height: 1)

        // Act
        let rendered = try ProfilePhotoRenderer.render(.data(picture), crop: leftHalf, limit: nil)
        let preview = ProfilePhotoRenderer.preview(.data(picture), side: 256)

        // Assert
        #expect(rendered.width == 512)
        #expect(rendered.height == 512)
        #expect(preview?.width == 256)
        #expect(preview?.height == 128)
    }

    /// A noisy picture whose first rendering is larger than the server's limit is rendered again until it fits.
    @Test func oversizedImageIsScaledBelowTheServerLimit() throws {
        // Arrange
        let picture = try Self.picture(width: 512, height: 512)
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
        var pixels: [UInt8] = []
        pixels.reserveCapacity(Self.rowBytes(width: width) * height)
        var state: UInt32 = 0x9E37_79B9
        for _ in 0..<height {
            for _ in 0..<(width * 3) {
                state = state &* 1_664_525 &+ 1_013_904_223
                pixels.append(UInt8(truncatingIfNeeded: state >> 24))
            }
            pixels += [UInt8](repeating: 0, count: Self.rowBytes(width: width) - width * 3)
        }
        return Self.bitmap(width: width, height: height, pixels: pixels)
    }

    /// A 24-bit BMP of `width` × `height` pixels of one grey, for tests whose subject is the picture's size and not how
    /// well it compresses; it costs next to nothing to build.
    static func plainPicture(width: Int, height: Int) -> Data {
        Self.bitmap(width: width, height: height, pixels: [UInt8](repeating: 0x80, count: Self.rowBytes(width: width) * height))
    }

    /// The bytes of one BMP row of `width` pixels, padded to four bytes.
    static func rowBytes(width: Int) -> Int {
        (width * 3 + 3) / 4 * 4
    }

    /// A 24-bit bottom-up BMP file of `width` × `height` whose padded rows are `pixels`.
    static func bitmap(width: Int, height: Int, pixels: [UInt8]) -> Data {
        var file: [UInt8] = Array("BM".utf8)
        file += Self.little(UInt32(54 + pixels.count)) + [0, 0, 0, 0] + Self.little(UInt32(54))
        file += Self.little(UInt32(40)) + Self.little(UInt32(width)) + Self.little(UInt32(height)) + [1, 0, 24, 0]
        file += Self.little(UInt32(0)) + Self.little(UInt32(pixels.count)) + Self.little(UInt32(2_835)) + Self.little(UInt32(2_835))
        file += Self.little(UInt32(0)) + Self.little(UInt32(0))
        return Data(file + pixels)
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
