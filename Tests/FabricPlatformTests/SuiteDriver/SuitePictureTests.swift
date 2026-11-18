import AppKit
import FabricPlatform
import Foundation
import Testing

/// The driver's `picture` read (row K7): a window's own drawing, read back without the screen, as a 32-bit top-down BMP
/// in the layout `screencapture -t bmp` writes, under a name that can never be a path; a socket without a folder for
/// pictures refuses the command.
@MainActor
struct SuitePictureTests {
    /// Two pixels, red then blue, are written blue-green-red-alpha, top row first (a negative height), after a 54-byte
    /// header that says 32 bits a pixel and no compression.
    @Test func aBitmapIsWrittenAsTopDownBGRA() throws {
        // Arrange
        let image = try #require(Self.image(width: 2, height: 1) { context in
            context.setFillColor(CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: 1, height: 1))
            context.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 1, alpha: 1))
            context.fill(CGRect(x: 1, y: 0, width: 1, height: 1))
        })

        // Act
        let bmp = try #require(SuitePicture.bmp(of: image))

        // Assert
        let bytes = [UInt8](bmp)
        #expect(bytes.count == 54 + 8)
        #expect(Array(bytes[0..<2]) == Array("BM".utf8))
        #expect(Self.int32(bytes, at: 10) == 54 && Self.int32(bytes, at: 18) == 2 && Self.int32(bytes, at: 22) == -1)
        #expect(bytes[28] == 32 && bytes[29] == 0 && Self.int32(bytes, at: 30) == 0)
        #expect(Array(bytes[54..<58]) == [0, 0, 255, 255], "\(Array(bytes[54..<58]))")
        #expect(Array(bytes[58..<62]) == [255, 0, 0, 255], "\(Array(bytes[58..<62]))")
    }

    /// The top row of a two-row image comes first: green over black is written green first.
    @Test func theTopRowComesFirst() throws {
        // Arrange
        let image = try #require(Self.image(width: 1, height: 2) { context in
            context.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: 1, height: 1))
            context.setFillColor(CGColor(srgbRed: 0, green: 1, blue: 0, alpha: 1))
            context.fill(CGRect(x: 0, y: 1, width: 1, height: 1))
        })

        // Act
        let bmp = try #require(SuitePicture.bmp(of: image))

        // Assert
        let bytes = [UInt8](bmp)
        #expect(Array(bytes[54..<58]) == [0, 255, 0, 255], "\(Array(bytes[54..<62]))")
        #expect(Array(bytes[58..<62]) == [0, 0, 0, 255], "\(Array(bytes[54..<62]))")
    }

    /// A window never put on screen is drawn in the appearance it was given: its window background reads dark in dark
    /// and light in light, from the window's own drawing.
    @Test func aWindowNeverShownIsDrawnInItsOwnAppearance() throws {
        // Arrange
        let light = Self.window(NSAppearance(named: .aqua))
        let dark = Self.window(NSAppearance(named: .darkAqua))

        // Act
        let lightDrawing = try #require(SuitePicture.drawing(of: light))
        let darkDrawing = try #require(SuitePicture.drawing(of: dark))

        // Assert
        let lightLevel = try #require(Self.middleLevel(of: lightDrawing))
        let darkLevel = try #require(Self.middleLevel(of: darkDrawing))
        #expect(!light.isVisible && !dark.isVisible)
        #expect(lightLevel > 200 && darkLevel < 80, "light \(lightLevel), dark \(darkLevel)")
    }

    /// Only 1 to 40 lowercase letters, digits and hyphens name a picture: never a path, never empty.
    @Test func onlyAPlainNameNamesAPicture() {
        // Act
        let taken = ["dark", "right-to-left", "k7-1", String(repeating: "a", count: 40)].map(SuitePicture.isName)
        let refused = ["", "../dark", "a/b", "Dark", "dark.bmp", " dark", String(repeating: "a", count: 41)].map(SuitePicture.isName)

        // Assert
        #expect(taken == [true, true, true, true])
        #expect(refused == Array(repeating: false, count: 7))
    }

    /// A socket that names no folder for pictures refuses `picture` as bad arguments and writes nothing.
    @Test func aSocketWithoutAFolderRefusesPictures() {
        // Arrange
        let pid = ProcessInfo.processInfo.processIdentifier

        // Act
        let answer = SuiteDriverCommands.answer(["picture", "\(pid)", "dark"], pid: pid) { NSApplication.shared }.answer

        // Assert
        #expect(answer.status == 64 && answer.out.isEmpty && answer.err.contains("no pictures"))
    }

    /// A titled window of 120 x 80 points in `appearance`, filled with the window background, never ordered in.
    static func window(_ appearance: NSAppearance?) -> NSWindow {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 120, height: 80), styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.appearance = appearance
        let content = NSBox(frame: NSRect(x: 0, y: 0, width: 120, height: 80))
        content.boxType = .custom
        content.borderWidth = 0
        content.fillColor = .windowBackgroundColor
        window.contentView = content
        return window
    }

    /// The red channel of the pixel in the middle of `image`, as an sRGB byte.
    static func middleLevel(of image: CGImage) -> Int? {
        guard let bmp = SuitePicture.bmp(of: image) else {
            return nil
        }
        let bytes = [UInt8](bmp)
        let at = 54 + ((image.height / 2) * image.width + image.width / 2) * 4
        return Int(bytes[at + 2])
    }

    /// A `width` x `height` sRGB image `draw` paints, origin at the bottom left.
    static func image(width: Int, height: Int, _ draw: (CGContext) -> Void) -> CGImage? {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
            let context = CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: space,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else {
            return nil
        }
        draw(context)
        return context.makeImage()
    }

    /// The little-endian signed 32-bit integer at `offset`.
    static func int32(_ bytes: [UInt8], at offset: Int) -> Int32 {
        Int32(bitPattern: UInt32(bytes[offset]) | UInt32(bytes[offset + 1]) << 8 | UInt32(bytes[offset + 2]) << 16 | UInt32(bytes[offset + 3]) << 24)
    }
}
