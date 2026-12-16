package import AppKit
internal import CoreImage

/// The emoji cache and the custom marks draw into transparent sRGB pixels at an explicit scale.
nonisolated package enum Bitmap {
    /// The CPU renders transparent pixels without a visible display or a GPU context.
    private static let blankContext = CIContext(
        options: [.workingColorSpace: NSNull(), .outputColorSpace: NSNull(), .useSoftwareRenderer: true])

    /// A transparent, colour-tagged bitmap at prescribed pixel dimensions.
    package static func transparent(pixelsWide: Int, pixelsHigh: Int) -> NSBitmapImageRep? {
        guard pixelsWide > 0, pixelsHigh > 0, let srgb = CGColorSpace(name: CGColorSpace.sRGB) else {
            return nil
        }
        let clear = CIImage(color: .clear).cropped(to: CGRect(x: 0, y: 0, width: pixelsWide, height: pixelsHigh))
        guard let pixels = blankContext.createCGImage(clear, from: clear.extent, format: .RGBA8, colorSpace: srgb) else {
            return nil
        }
        return NSBitmapImageRep(cgImage: pixels)
    }
}
