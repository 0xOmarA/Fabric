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
