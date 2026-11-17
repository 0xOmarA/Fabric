import CoreGraphics
import FabricJSON
import FabricMedia
import FabricProtocol
import Foundation
import ImageIO
import Testing

/// The blurred preview a picture message carries (`BlurPreview`): read from either field other clients write, decoded
/// into a small picture of the picture's shape, and refused when malformed.
struct BlurPreviewTests {
    /// A one-component preview of a colour decodes to that colour everywhere, at 32 pixels on the long side and the
    /// picture's shape.
    @Test func aPreviewOfOneColourDecodesToThatColour() throws {
        // Arrange
        let hash = Self.hash(ofColour: 0x3366CC)

        // Act
        let preview = try #require(BlurPreview(hash: hash))
        let image = try #require(preview.image(aspect: 2))

        // Assert
        #expect(image.width == 32)
        #expect(image.height == 16)
        let pixels = try Self.pixels(of: image)
        #expect(pixels.allSatisfy { abs(Int($0.red) - 0x33) <= 1 && abs(Int($0.green) - 0x66) <= 1 && abs(Int($0.blue) - 0xCC) <= 1 })
    }

    /// A many-component preview (the BlurHash format's own example) decodes to a picture that is not one colour.
    @Test func aPreviewWithComponentsVaries() throws {
        // Arrange
        let preview = try #require(BlurPreview(hash: "LEHV6nWB2yk8pyo0adR*.7kCMdnj"))

        // Act
        let pixels = try Self.pixels(of: try #require(preview.image(aspect: 1)))

        // Assert
        #expect(Set(pixels.map(\.red)).count > 4)
    }

    /// The preview is read from `xyz.amorgan.blurhash` and from `blurhash`, and from nothing else.
    @Test(arguments: ["xyz.amorgan.blurhash", "blurhash", "thumbhash"])
    func thePreviewIsReadFromEitherField(_ field: String) {
        // Arrange
        var extensions = JSONObject()
        extensions[JSONKey(field)] = .string(Self.hash(ofColour: 0xFF0000))

        // Act
        let preview = BlurPreview(info: MediaInfo(extensions: extensions))

        // Assert
        #expect((preview != nil) == BlurPreview.fields.contains(field))
    }

    /// A string outside the alphabet, of a length its size flag does not give, or too short gives no preview.
    @Test(arguments: ["", "00000", "LEHV6nWB2yk8pyo0adR*.7kCMdn", "LEHV6nWB2yk8pyo0adR*.7kCMdnj0", "LEHV6nWB2yk8pyo0adR*.7kCMd\u{e9}j", "0000 0"])
    func aMalformedPreviewIsRefused(_ hash: String) {
        // Arrange
        let text = hash

        // Act
        let preview = BlurPreview(hash: text)

        // Assert
        #expect(preview == nil)
    }

    /// A one-component hash of `colour` (24-bit sRGB): size flag 0, any maximum, the colour in four base 83 digits.
    static func hash(ofColour colour: Int) -> String {
        let alphabet = Array("0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz#$%*+,-.:;=?@[]^_{|}~")
        var digits: [Character] = []
        var value = colour
        for _ in 0..<4 {
            digits.insert(alphabet[value % 83], at: 0)
            value /= 83
        }
        return "00" + String(digits)
    }

    /// The RGB of every pixel of `image`, read back through a PNG.
    static func pixels(of image: CGImage) throws -> [(red: UInt8, green: UInt8, blue: UInt8)] {
        let data = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(data, "com.microsoft.bmp" as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        #expect(CGImageDestinationFinalize(destination))
        let bytes = [UInt8](data as Data)
        let offset = Int(bytes[10]) | Int(bytes[11]) << 8
        let bitsPerPixel = Int(bytes[28])
        let stride = bitsPerPixel / 8
        let rowBytes = (image.width * stride + 3) / 4 * 4
        var result: [(red: UInt8, green: UInt8, blue: UInt8)] = []
        for row in 0..<image.height {
            for column in 0..<image.width {
                let index = offset + row * rowBytes + column * stride
                result.append((red: bytes[index + 2], green: bytes[index + 1], blue: bytes[index]))
            }
        }
        return result
    }
}
