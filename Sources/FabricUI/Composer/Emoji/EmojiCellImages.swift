internal import AppKit
internal import FabricComponents

/// The picker's colour glyphs have a fixed font, cell and baseline. Reuse just their transparent
/// pixels while the selection, background and accessible button stay live. Each scale keeps a
/// bounded set of the public emoji catalogue, shared by message and reaction pickers.
@MainActor
final class EmojiCellImages {
    private static let standard = EmojiCellImages(scale: 1)
    private static let retina = EmojiCellImages(scale: 2)

    private let images = NSCache<NSString, CGImage>()
    private let backing: NSBitmapImageRep
    private let drawing: NSGraphicsContext
    private let cell = CGRect(origin: .zero, size: EmojiGridLayout.cell)

    /// Core Graphics places the bottom edge first in the grid's flipped coordinates.
    private static let unit: CGFloat = 1
    private static let upright = CGAffineTransform(scaleX: unit, y: -unit)

    /// Keep the ordinary text path for rotations, zooming and fractional pixels.
    static func matching(_ context: CGContext) -> EmojiCellImages? {
        // AppKit can record the layer with an identity CTM even on a Retina screen.
        let transform = context.userSpaceToDeviceSpaceTransform
        guard transform.b == 0, transform.c == 0, transform.d == -transform.a,
            transform.tx.rounded() == transform.tx, transform.ty.rounded() == transform.ty
        else { return nil }
        switch transform.a {
        case 1: return standard
        case 2: return retina
        default: return nil
        }
    }

    private init?(scale: Int) {
        let size = EmojiGridLayout.cell
        guard let bitmap = FabricComponents.ComponentGallery.blankBitmap(
            pixelsWide: Int(size.width) * scale, pixelsHigh: Int(size.height) * scale),
            let context = NSGraphicsContext(bitmapImageRep: bitmap)?.cgContext
        else { return nil }
        // The bitmap owns the context's storage. Keep it for as long as the drawing context.
        backing = bitmap
        context.translateBy(x: 0, y: CGFloat(bitmap.pixelsHigh))
        context.scaleBy(x: CGFloat(scale), y: -CGFloat(scale))
        drawing = NSGraphicsContext(cgContext: context, flipped: true)
        images.countLimit = 384
    }

    func paint(_ emoji: String, font: NSFont, in frame: CGRect, context: CGContext) {
        guard let image = image(for: emoji, font: font) else {
            Self.draw(emoji, font: font, in: frame)
            return
        }
        context.saveGState()
        context.translateBy(x: frame.minX, y: frame.maxY)
        context.concatenate(Self.upright)
        context.draw(image, in: cell)
        context.restoreGState()
    }

    /// Each snapshot has its own pixels. The scratch cell is clear for the next glyph.
    private func image(for emoji: String, font: NSFont) -> CGImage? {
        let key = emoji as NSString
        if let cached = images.object(forKey: key) { return cached }
        let context = drawing.cgContext
        context.clear(cell)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = drawing
        Self.draw(emoji, font: font, in: cell)
        NSGraphicsContext.restoreGraphicsState()
        guard let image = context.makeImage() else { return nil }
        images.setObject(image, forKey: key)
        return image
    }

    static func draw(_ emoji: String, font: NSFont, in cell: CGRect) {
        let text = NSAttributedString(string: emoji, attributes: [.font: font])
        let size = text.size()
        text.draw(at: CGPoint(x: cell.midX - size.width / 2, y: cell.midY - size.height / 2))
    }
}
