import AppKit
import FabricUI
import Foundation

/// The pixels of a render or an image, drawn once into 8-bit RGBA in sRGB and read as plain bytes, so a probe that
/// scans every pixel allocates nothing per pixel (`NSBitmapImageRep.colorAt` makes an `NSColor` for each one). Row 0 is
/// the top row, as `colorAt` counts.
///
/// ```swift
/// let grid = try PixelGrid(try GalleryRenderer.bitmap(of: view))
/// let corner = grid.hex(x: 2, y: 2)
/// ```
struct PixelGrid: Equatable {
    /// Columns.
    let width: Int
    /// Rows.
    let height: Int
    /// Bytes from one row's start to the next's.
    private let bytesPerRow: Int
    /// Premultiplied red, green, blue and alpha bytes, row by row from the top.
    private let bytes: [UInt8]

    /// The pixels of `rep`, converted into sRGB if it is in another colour space. A render's bitmap
    /// (`GalleryRenderer.blankBitmap`) already has the grid's layout, so its bytes are taken as they are.
    init(_ rep: NSBitmapImageRep) throws(PixelGridError) {
        let direct = autoreleasepool { rep.cgImage.flatMap { Self(layoutOf: $0) } }
        if let direct {
            self = direct
        } else if let image = rep.cgImage {
            try self.init(image: image)
        } else {
            throw .unreadable
        }
    }

    /// The bytes of `image` when it is already 8-bit RGBA, premultiplied alpha last, in sRGB; nothing otherwise.
    private init?(layoutOf image: CGImage) {
        guard image.bitsPerPixel == 32, image.bitsPerComponent == 8, image.alphaInfo == .premultipliedLast,
            image.byteOrderInfo == .orderDefault || image.byteOrderInfo == .order32Big, image.colorSpace?.name == CGColorSpace.sRGB,
            let data = image.dataProvider?.data as Data?, data.count >= image.bytesPerRow * image.height
        else {
            return nil
        }
        self.init(width: image.width, height: image.height, bytesPerRow: image.bytesPerRow, bytes: [UInt8](data))
    }

    /// The pixels of `image`, converted into sRGB if it is in another colour space.
    init(image: CGImage) throws(PixelGridError) {
        try self.init(width: image.width, height: image.height) { context in
            context.cgContext.interpolationQuality = .none
            context.cgContext.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        }
    }

    /// `image` drawn to fill exactly `width` by `height` pixels, so its geometry is read at a fixed pixel size
    /// whatever representations it carries and whatever the display's backing scale.
    @MainActor
    init(drawing image: NSImage, width: Int, height: Int) throws(PixelGridError) {
        try self.init(width: width, height: height) { context in
            image.draw(in: CGRect(x: 0, y: 0, width: width, height: height))
        }
    }

    /// `path` moved by `offset` points and filled without antialiasing in opaque black on a `width` by `height` grid,
    /// one pixel per point: each pixel is opaque exactly when the rasterizer finds the pixel's centre inside the path,
    /// so two paths cover the same grid points when their grids are equal.
    init(filling path: CGPath, width: Int, height: Int, offset: CGPoint) throws(PixelGridError) {
        try self.init(width: width, height: height) { context in
            let graphics = context.cgContext
            graphics.setShouldAntialias(false)
            graphics.translateBy(x: offset.x, y: offset.y)
            graphics.addPath(path)
            graphics.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 1))
            graphics.fillPath()
        }
    }

    /// A grid of `width` by `height` pixels that `draw` paints, as the current graphics context, into a transparent
    /// 8-bit RGBA sRGB bitmap (`GalleryRenderer.blankBitmap`), read back as bytes.
    private init(width: Int, height: Int, draw: (NSGraphicsContext) -> Void) throws(PixelGridError) {
        // In its own autorelease pool, so the drawing bitmap and its copies go now, not when the run loop drains.
        self = try autoreleasepool { () -> Result<PixelGrid, PixelGridError> in
            guard let rep = try? GalleryRenderer.blankBitmap(pixelsWide: width, pixelsHigh: height), let context = NSGraphicsContext(bitmapImageRep: rep) else {
                return .failure(.unreadable)
            }
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = context
            draw(context)
            context.flushGraphics()
            NSGraphicsContext.restoreGraphicsState()
            guard let drawn = rep.cgImage, let grid = PixelGrid(layoutOf: drawn), grid.width == width, grid.height == height else {
                return .failure(.unreadable)
            }
            return .success(grid)
        }.get()
    }

    /// The colour at a point of a render at scale 2 (points from the top leading corner): the pixel under the point's
    /// centre.
    func colour(atPoint point: CGPoint) -> SRGBValue {
        self[x: Int((point.x * 2).rounded(.down)), y: Int((point.y * 2).rounded(.down))]
    }

    /// The colour at (`x`, `y`) with its alpha, un-premultiplied; transparent black outside the grid.
    subscript(x x: Int, y y: Int) -> SRGBValue {
        guard x >= 0, y >= 0, x < width, y < height else {
            return SRGBValue(red: 0, green: 0, blue: 0, alpha: 0)
        }
        let offset = y * bytesPerRow + x * 4
        let alpha = CGFloat(bytes[offset + 3]) / 255
        guard alpha > 0 else {
            return SRGBValue(red: 0, green: 0, blue: 0, alpha: 0)
        }
        return SRGBValue(
            red: min(1, CGFloat(bytes[offset]) / 255 / alpha), green: min(1, CGFloat(bytes[offset + 1]) / 255 / alpha),
            blue: min(1, CGFloat(bytes[offset + 2]) / 255 / alpha), alpha: alpha)
    }

    /// The `width` by `height` pixels whose top left pixel is (`x`, `y`), when they lie wholly in this grid; nothing
    /// otherwise.
    func cropped(x: Int, y: Int, width: Int, height: Int) -> PixelGrid? {
        guard x >= 0, y >= 0, width > 0, height > 0, x + width <= self.width, y + height <= self.height else {
            return nil
        }
        var bytes: [UInt8] = []
        bytes.reserveCapacity(width * height * 4)
        for row in y..<(y + height) {
            let start = row * bytesPerRow + x * 4
            bytes.append(contentsOf: self.bytes[start..<(start + width * 4)])
        }
        return PixelGrid(width: width, height: height, bytesPerRow: width * 4, bytes: bytes)
    }

    /// A grid over `bytes` as they are.
    private init(width: Int, height: Int, bytesPerRow: Int, bytes: [UInt8]) {
        self.width = width
        self.height = height
        self.bytesPerRow = bytesPerRow
        self.bytes = bytes
    }

    /// Whether two grids hold the same pixels, byte for byte, whatever padding ends their rows. Rows are compared as
    /// `Data`, which compares its bytes in one call, so a sheet's megabytes compare in milliseconds even in a debug
    /// build (comparing the arrays element by element there takes about a second).
    static func == (left: PixelGrid, right: PixelGrid) -> Bool {
        guard left.width == right.width, left.height == right.height else {
            return false
        }
        return (0..<left.height).allSatisfy { y in Data(left.row(y)) == Data(right.row(y)) }
    }

    /// Whether row `y` holds the same bytes in this grid and `other`, both as wide as each other, compared as `Data` in
    /// one call (see `==`): a scan for changed pixels skips such a row without reading its pixels one by one.
    func rowMatches(_ other: PixelGrid, y: Int) -> Bool {
        width == other.width && y >= 0 && y < height && y < other.height && Data(row(y)) == Data(other.row(y))
    }

    /// The bytes of row `y`, padding left out.
    private func row(_ y: Int) -> ArraySlice<UInt8> {
        let start = y * bytesPerRow
        return bytes[start..<(start + width * 4)]
    }

    /// The red component at (`x`, `y`), un-premultiplied; 0 outside the grid or where nothing is drawn. Cheaper than
    /// the whole colour, for scans that read one channel of every pixel.
    func red(x: Int, y: Int) -> CGFloat {
        guard x >= 0, y >= 0, x < width, y < height else {
            return 0
        }
        let offset = y * bytesPerRow + x * 4
        let alpha = bytes[offset + 3]
        guard alpha > 0 else {
            return 0
        }
        return min(1, CGFloat(bytes[offset]) / CGFloat(alpha))
    }

    /// The four stored bytes at (`x`, `y`) (premultiplied red, green, blue and alpha) as one `0xRRGGBBAA` word; 0
    /// outside the grid. Two pixels with the same word have the same colour, so a scan compares words before it works
    /// out a colour, which costs a division per channel.
    func packed(x: Int, y: Int) -> UInt32 {
        guard x >= 0, y >= 0, x < width, y < height else {
            return 0
        }
        let offset = y * bytesPerRow + x * 4
        return UInt32(bytes[offset]) << 24 | UInt32(bytes[offset + 1]) << 16 | UInt32(bytes[offset + 2]) << 8 | UInt32(bytes[offset + 3])
    }

    /// The colour at (`x`, `y`) as `0xRRGGBB`, alpha left out.
    func hex(x: Int, y: Int) -> UInt32 {
        self[x: x, y: y].hex
    }
}

/// Why a grid could not be made.
enum PixelGridError: Error {
    /// The image has no pixels, or no sRGB bitmap could hold them in the expected layout.
    case unreadable
}
