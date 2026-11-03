internal import FabricCore
package import Foundation
internal import ImageIO
internal import os

/// The thumbnail decode a preparation hands ImageIO (ES 1.5.7, AA 7.7): one value that both builds the options
/// `CGImageSourceCreateThumbnailAtIndex` receives and is reported to the preparer's `ThumbnailDecodeObserver`, so what a
/// test or a log line reads is the decode ImageIO was asked for, not a plan computed beside it.
package struct ThumbnailRequest: Sendable, Hashable {
    /// The thumbnail's longest side in pixels (`kCGImageSourceThumbnailMaxPixelSize`).
    package let maxPixelSize: Int
    /// Every how many stored pixels ImageIO reads in each direction (`kCGImageSourceSubsampleFactor`); `.one` reads all.
    package let subsampling: SubsampleFactor
    /// The pixels the decode holds at once: the stored pixels divided by the square of `subsampling`, rounded up.
    package let decodedPixels: Int64

    /// A decode of `image` at `subsampling` into a thumbnail whose longest side is `longest` pixels.
    init(of image: SniffedImageFacts, longest: Int, subsampling: SubsampleFactor) {
        maxPixelSize = longest
        self.subsampling = subsampling
        decodedPixels = subsampling.decodedPixels(of: image)
    }

    /// ImageIO's options for this decode, orientation applied and the thumbnail made from the image even when the file
    /// embeds one; the subsample factor is set only when it skips pixels, which keeps ES 1.5.7's full decode unchanged.
    package var options: CFDictionary {
        var options: [CFString: Any] = [
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
        ]
        if subsampling != .one {
            options[kCGImageSourceSubsampleFactor] = subsampling.rawValue
        }
        return options as CFDictionary
    }
}

/// Where a preparer reports each thumbnail decode it asks ImageIO for (AA 7.7): the agent's footprint bound is a
/// property of these requests, so the decode is checked by what was requested rather than by a memory reading.
package protocol ThumbnailDecodeObserver: Sendable {
    /// ImageIO is about to decode a thumbnail as `request` says.
    func decoding(_ request: ThumbnailRequest)
}

/// The production observer: one debug line per decode, so a footprint report can be matched to the decode that caused it.
package struct LoggedThumbnailDecodes: ThumbnailDecodeObserver {
    /// An observer that logs.
    package init() {}

    /// Logs `request` under `Log.media`.
    package func decoding(_ request: ThumbnailRequest) {
        Log.media.debug(
            "thumbnail decode: \(request.decodedPixels, privacy: .public) pixels at subsample \(request.subsampling.rawValue, privacy: .public)")
    }
}
