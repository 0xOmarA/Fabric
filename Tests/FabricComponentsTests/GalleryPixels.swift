import AppKit
import Foundation
import Testing

/// A copy of the render in sRGB RGBA with a known byte order.
struct GalleryPixels {
    /// Pixel columns.
    let width: Int
    /// Pixel rows, starting at the top.
    let height: Int
    /// The distance in bytes between consecutive rows.
    private let stride: Int
    /// The premultiplied channels, red first and alpha last.
    private let bytes: Data

    /// Reads RGBA from the bitmap produced by the offscreen gallery.
    init(_ bitmap: NSBitmapImageRep) throws {
        let image = try #require(bitmap.cgImage)
        try #require(image.bitsPerPixel == 32 && image.bitsPerComponent == 8 && image.alphaInfo == .premultipliedLast)
        width = image.width
        height = image.height
        stride = image.bytesPerRow
        bytes = try #require(image.dataProvider?.data as Data?)
        try #require(bytes.count >= stride * height)
    }

    /// The premultiplied channels of the pixel at column x and top-down row y, red first and alpha last; all zero outside
    /// the drawing.
    func channels(x: Int, y: Int) -> (UInt8, UInt8, UInt8, UInt8) {
        guard x >= 0, y >= 0, x < width, y < height else {
            return (0, 0, 0, 0)
        }
        let index = y * stride + x * 4
        return (bytes[index], bytes[index + 1], bytes[index + 2], bytes[index + 3])
    }

    /// The largest difference of any premultiplied channel between this drawing's pixel and `other`'s at one place, from
    /// 0 to 1: what comparing their colours alpha weighted gives, read from the bytes without making a colour per pixel.
    func distance(to other: GalleryPixels, x: Int, y: Int) -> CGFloat {
        distance(x: x, y: y, to: other.channels(x: x, y: y))
    }

    /// The largest difference of any premultiplied channel between the pixel at one place and `channels`, from 0 to 1.
    func distance(x: Int, y: Int, to channels: (UInt8, UInt8, UInt8, UInt8)) -> CGFloat {
        let own = self.channels(x: x, y: y)
        let largest = max(
            abs(Int(own.0) - Int(channels.0)), abs(Int(own.1) - Int(channels.1)), abs(Int(own.2) - Int(channels.2)),
            abs(Int(own.3) - Int(channels.3)))
        return CGFloat(largest) / 255
    }

    /// A pixel at column x and top-down row y.
    func colour(x: Int, y: Int) -> NSColor {
        guard x >= 0, y >= 0, x < width, y < height else {
            return NSColor(srgbRed: 0, green: 0, blue: 0, alpha: 0)
        }
        let index = y * stride + x * 4
        let alpha = CGFloat(bytes[index + 3])
        guard alpha > 0 else {
            return NSColor(srgbRed: 0, green: 0, blue: 0, alpha: 0)
        }
        return NSColor(
            srgbRed: CGFloat(bytes[index]) / alpha, green: CGFloat(bytes[index + 1]) / alpha,
            blue: CGFloat(bytes[index + 2]) / alpha, alpha: alpha / 255)
    }
}
