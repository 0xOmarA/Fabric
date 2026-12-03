package import AppKit

/// Where a symbol image's ink lies inside the image (DESIGN.md C1, C21): a symbol image is wider and taller than what
/// it draws, by padding that differs from symbol to symbol, so a glyph that must fill a share of a circle or match a
/// measured size is placed by its drawn ink, not by its image size.
///
/// ```swift
/// let ink = SymbolInk.bounds(of: symbol)   // in the image's own coordinates, y up
/// ```
nonisolated package enum SymbolInk {
    /// How much the image is magnified before it is measured: at least two pixels per point, so the box is within half
    /// a point of the drawing at the image's size (a hundredth of the 100 pt symbols the monogram measures).
    private static let measuringScale: CGFloat = 2

    /// The box, in `image`'s coordinates (points, y up, as an unflipped context draws it), of every pixel the image
    /// covers by more than half; nothing when the image draws nothing.
    package static func bounds(of image: NSImage) -> CGRect? {
        let size = image.size
        guard size.width.isFinite, size.height.isFinite, size.width > 0, size.height > 0, size.width < 1_024, size.height < 1_024 else {
            return nil
        }
        // The image drawn magnified from the bottom left of a larger one, so the box maps back to the image exactly
        // whatever backing scale the larger image's bitmap takes.
        let magnified = NSImage(size: CGSize(width: size.width * measuringScale, height: size.height * measuringScale), flipped: false) { rect in
            image.draw(in: rect)
            return true
        }
        guard let tiff = magnified.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff), let drawn = rep.cgImage,
            let data = drawn.dataProvider?.data as Data?, drawn.bitsPerPixel == 32, drawn.bitsPerComponent == 8,
            [.premultipliedLast, .last].contains(drawn.alphaInfo), drawn.bitmapInfo.intersection(.byteOrderMask).isEmpty,
            drawn.bytesPerRow >= drawn.width &* 4, data.count >= drawn.bytesPerRow &* drawn.height
        else {
            return nil
        }
        let pixelsPerPoint = CGFloat(drawn.width) / size.width
        return box(alpha: data, width: drawn.width, height: drawn.height, bytesPerRow: drawn.bytesPerRow).map { pixels in
            // Rows run top down in the bitmap; the box is returned y up.
            CGRect(
                x: CGFloat(pixels.minX) / pixelsPerPoint, y: CGFloat(drawn.height &- pixels.maxY &- 1) / pixelsPerPoint,
                width: CGFloat(pixels.maxX &- pixels.minX &+ 1) / pixelsPerPoint, height: CGFloat(pixels.maxY &- pixels.minY &+ 1) / pixelsPerPoint)
        }
    }

    /// The pixel box of the RGBA bitmap's pixels whose alpha is over half, rows top down.
    private static func box(alpha data: Data, width: Int, height: Int, bytesPerRow: Int) -> PixelBox? {
        var found: PixelBox?
        for row in 0..<height {
            let start = data.startIndex &+ row &* bytesPerRow
            for column in 0..<width where data[start &+ column &* 4 &+ 3] > 127 {
                found = PixelBox(
                    minX: min(found?.minX ?? column, column), minY: min(found?.minY ?? row, row), maxX: max(found?.maxX ?? column, column),
                    maxY: max(found?.maxY ?? row, row))
            }
        }
        return found
    }
}

/// A box of pixels, inclusive, rows top down.
nonisolated private struct PixelBox {
    /// The leftmost covered column.
    let minX: Int
    /// The topmost covered row.
    let minY: Int
    /// The rightmost covered column.
    let maxX: Int
    /// The lowest covered row.
    let maxY: Int
}

/// Native transport glyphs keep their system size beside the playback sliders.
@MainActor
enum VideoTransportSymbol {
    static var volume: NSImage? { NSImage(systemSymbolName: "speaker.wave.2", accessibilityDescription: nil) }
    static func playback(playing: Bool) -> NSImage? {
        NSImage(systemSymbolName: playing ? "pause.fill" : "play.fill", accessibilityDescription: nil)
    }
}
