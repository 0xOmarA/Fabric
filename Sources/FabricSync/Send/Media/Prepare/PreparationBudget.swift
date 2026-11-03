/// How much decoding a preparation may do (AA 7.7, CR-W12-60). The interface keeps ES 1.5.7's behaviour exactly; the
/// agent bounds every decode so a preparation stays inside its 40 MB footprint: a thumbnail decodes subsampled where
/// ImageIO can (JPEG, HEIF, PNG, TIFF), a format without subsampling over 4 megapixels gets no thumbnail, and a still
/// image whose location only a re-encode removes is re-encoded up to 4 megapixels and refused above that, never sent
/// with its location.
package enum PreparationBudget: Sendable, Hashable {
    /// The interface: ES 1.5.7 unchanged.
    case interface
    /// The agent: every decode bounded by `agentPixelLimit`.
    case agent

    /// The most pixels the agent decodes at once: 4 megapixels, 16 MB of RGBA.
    package static let agentPixelLimit: Int64 = 4_000_000

    /// How the thumbnail of `image` is decoded when its longest side becomes `longest` pixels.
    package func thumbnailDecode(of image: SniffedImageFacts, longest: Int) -> ThumbnailDecode {
        switch self {
        case .interface:
            return .full
        case .agent:
            switch image.decoding {
            case .fullOnly:
                return image.pixels > Self.agentPixelLimit ? .skipped : .full
            case .subsampling:
                let factor = SubsampleFactor.largest(keeping: longest, of: image.longestSide)
                return factor.decodedPixels(of: image) > Self.agentPixelLimit ? .skipped : factor == .one ? .full : .subsampled(factor)
            }
        }
    }

    /// Whether a re-encode of an image of `pixels` stays within the budget.
    package func allowsReencoding(pixels: Int64) -> Bool {
        switch self {
        case .interface: true
        case .agent: pixels <= Self.agentPixelLimit
        }
    }
}

/// The facts of an image a decode plan needs: its stored size and whether its format subsamples.
package struct SniffedImageFacts: Sendable, Hashable {
    /// The stored width times height.
    package let pixels: Int64
    /// The longer stored side.
    package let longestSide: Int
    /// Whether ImageIO decodes the format subsampled.
    package let decoding: ImageDecodingKind

    /// Facts of an image `width` by `height` pixels whose format decodes as `decoding`.
    package init(width: Int, height: Int, decoding: ImageDecodingKind) {
        let product = Int64(width).multipliedReportingOverflow(by: Int64(height))
        pixels = product.overflow ? .max : product.partialValue
        longestSide = max(width, height)
        self.decoding = decoding
    }
}

/// Whether ImageIO decodes a format subsampled (`kCGImageSourceSubsampleFactor`).
package enum ImageDecodingKind: Sendable, Hashable {
    /// JPEG, HEIF, PNG and TIFF.
    case subsampling
    /// GIF, BMP and the rest read every pixel.
    case fullOnly
}

/// How a thumbnail is decoded.
package enum ThumbnailDecode: Sendable, Hashable {
    /// Every pixel (the interface, and small images of any format).
    case full
    /// Every `factor`th pixel in each direction.
    case subsampled(SubsampleFactor)
    /// Not at all: the attachment goes without a thumbnail (`ThumbnailUnavailable.overBudget`).
    case skipped
}

/// The subsample factors ImageIO accepts.
package enum SubsampleFactor: Int, Sendable, Hashable, CaseIterable {
    /// Every pixel.
    case one = 1
    /// Every second pixel.
    case two = 2
    /// Every fourth pixel.
    case four = 4
    /// Every eighth pixel.
    case eight = 8

    /// The largest factor whose decode still has `needed` pixels on a side that is `side` pixels stored, so the
    /// thumbnail loses nothing a full decode would give it.
    static func largest(keeping needed: Int, of side: Int) -> SubsampleFactor {
        allCases.reversed().first { side / $0.rawValue >= needed } ?? .one
    }

    /// The pixels a decode of `image` at this factor holds.
    func decodedPixels(of image: SniffedImageFacts) -> Int64 {
        let divisor = Int64(rawValue) * Int64(rawValue)
        return image.pixels / divisor + (image.pixels % divisor == 0 ? 0 : 1)
    }
}
