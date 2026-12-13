internal import AppKit
internal import CoreImage

/// The background always covers the viewer, independent of the foreground's zoom.
/// Apply the viewer's 40 point Gaussian to a small image. Sampling alone
/// leaves distinct bands on contrasting edges.
@MainActor
package final class MediaViewerBacking {
    private let source: CIImage
    private var cached: NSImage?
    private static let pitch: CGFloat = 6
    private nonisolated static let renderer = CIContext(options: [.cacheIntermediates: false, .workingColorSpace: NSNull()])

    /// Pay Core Image's one-time setup cost off the drawing thread, between
    /// the first press and release. This work never reads the selected photo.
    @concurrent nonisolated package static func prepare() async {
        _ = renderer
    }

    init(_ pixels: CGImage) {
        source = CIImage(cgImage: pixels)
    }

    func image(covering area: CGSize) -> NSImage? {
        guard area.width > 0, area.height > 0 else { return nil }
        let width = Int(ceil(area.width / Self.pitch))
        let height = Int(ceil(area.height / Self.pitch))
        let size = CGSize(width: width, height: height)
        if let cached, cached.size == size { return cached }
        let bounds = CGRect(origin: .zero, size: size)
        let scale = max(size.width / source.extent.width, size.height / source.extent.height)
        let scaled = source.transformed(by: CGAffineTransform(scaleX: scale, y: scale), highQualityDownsample: true)
        let crop = CGRect(x: (scaled.extent.midX - bounds.midX).rounded(), y: (scaled.extent.midY - bounds.midY).rounded(), width: size.width, height: size.height)
        let blur = scaled.clampedToExtent().composited(over: CIImage(color: .black))
            .applyingGaussianBlur(sigma: MediaViewerMetrics.backingBlur / Self.pitch)
        guard let result = Self.renderer.createCGImage(blur, from: crop) else { return nil }
        let image = NSImage(cgImage: result, size: size)
        cached = image
        return image
    }
}
