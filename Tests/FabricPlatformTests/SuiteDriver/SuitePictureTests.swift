import AppKit
import FabricPlatform
import Foundation
import Testing

/// The driver's `picture` read (row K7): a window's own drawing, read back without the screen, as a 32-bit top-down BMP
/// in the layout `screencapture -t bmp` writes, under a name that can never be a path; a socket without a folder for
/// pictures refuses the command.
@MainActor
struct SuitePictureTests {
    /// A window drawn red on its left and blue on its right is written blue-green-red-alpha, left to right, after a
    /// 54-byte header that says 32 bits a pixel, no compression and a negative height (rows top to bottom).
    @Test func aDrawingIsWrittenAsTopDownBGRA() throws {
        // Arrange
        let window = Self.window(width: 4, height: 2, boxes: [
            (NSRect(x: 0, y: 0, width: 2, height: 2), NSColor(srgbRed: 1, green: 0, blue: 0, alpha: 1)),
            (NSRect(x: 2, y: 0, width: 2, height: 2), NSColor(srgbRed: 0, green: 0, blue: 1, alpha: 1)),
        ])
        let drawing = try #require(SuitePicture.drawing(of: window))

        // Act
        let bmp = try #require(SuitePicture.bmp(of: drawing))

        // Assert
        let bytes = [UInt8](bmp)
        let width = drawing.width, height = drawing.height
        #expect(bytes.count == 54 + width * height * 4)
        #expect(Array(bytes[0..<2]) == Array("BM".utf8))
        #expect(Self.int32(bytes, at: 10) == 54 && Self.int32(bytes, at: 18) == Int32(width) && Self.int32(bytes, at: 22) == -Int32(height))
        #expect(bytes[28] == 32 && bytes[29] == 0 && Self.int32(bytes, at: 30) == 0)
        #expect(Self.near(Self.pixel(bytes, width: width, x: 0, y: 0), [0, 0, 255, 255]), "\(Self.pixel(bytes, width: width, x: 0, y: 0))")
        #expect(Self.near(Self.pixel(bytes, width: width, x: width - 1, y: 0), [255, 0, 0, 255]), "\(Self.pixel(bytes, width: width, x: width - 1, y: 0))")
    }

    /// The top row comes first: a window drawn green over black is written green first, black last.
    @Test func theTopRowComesFirst() throws {
        // Arrange
        let window = Self.window(width: 2, height: 4, boxes: [
            (NSRect(x: 0, y: 0, width: 2, height: 2), NSColor(srgbRed: 0, green: 0, blue: 0, alpha: 1)),
            (NSRect(x: 0, y: 2, width: 2, height: 2), NSColor(srgbRed: 0, green: 1, blue: 0, alpha: 1)),
        ])
        let drawing = try #require(SuitePicture.drawing(of: window))

        // Act
        let bmp = try #require(SuitePicture.bmp(of: drawing))

        // Assert
        let bytes = [UInt8](bmp)
        let first = Self.pixel(bytes, width: drawing.width, x: 0, y: 0), last = Self.pixel(bytes, width: drawing.width, x: 0, y: drawing.height - 1)
        #expect(Self.near(first, [0, 255, 0, 255]), "\(first)")
        #expect(Self.near(last, [0, 0, 0, 255]), "\(last)")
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
        // Arrange
        let plain = ["dark", "right-to-left", "k7-1", String(repeating: "a", count: 40)]
        let other = ["", "../dark", "a/b", "Dark", "dark.bmp", " dark", String(repeating: "a", count: 41)]

        // Act
        let taken = plain.map(SuitePicture.isName)
        let refused = other.map(SuitePicture.isName)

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
        return Int(pixel([UInt8](bmp), width: image.width, x: image.width / 2, y: image.height / 2)[2])
    }

    /// A borderless window of `width` x `height` points holding `boxes`, each a frame filled with its colour, never
    /// ordered in.
    static func window(width: CGFloat, height: CGFloat, boxes: [(NSRect, NSColor)]) -> NSWindow {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: height), styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        let content = NSView(frame: NSRect(x: 0, y: 0, width: width, height: height))
        for (frame, colour) in boxes {
            let box = NSBox(frame: frame)
            box.boxType = .custom
            box.borderWidth = 0
            box.fillColor = colour
            content.addSubview(box)
        }
        window.contentView = content
        return window
    }

    /// The four bytes of the pixel at `x`, `y` (top left) of a BMP `width` pixels wide whose rows run top to bottom.
    static func pixel(_ bytes: [UInt8], width: Int, x: Int, y: Int) -> [UInt8] {
        let at = 54 + (y * width + x) * 4
        return Array(bytes[at..<(at + 4)])
    }

    /// Whether `found` is `wanted` within 3 a channel (a colour conversion's rounding).
    static func near(_ found: [UInt8], _ wanted: [UInt8]) -> Bool {
        found.count == wanted.count && zip(found, wanted).allSatisfy { abs(Int($0) - Int($1)) <= 3 }
    }

    /// The little-endian signed 32-bit integer at `offset`.
    static func int32(_ bytes: [UInt8], at offset: Int) -> Int32 {
        Int32(bitPattern: UInt32(bytes[offset]) | UInt32(bytes[offset + 1]) << 8 | UInt32(bytes[offset + 2]) << 16 | UInt32(bytes[offset + 3]) << 24)
    }
}
