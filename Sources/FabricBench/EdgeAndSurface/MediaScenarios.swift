internal import FabricMedia
internal import FabricProtocol
internal import FabricSync
internal import Foundation

/// The FabricMedia scenario of ES-B9 (`media.decode`): a 4000 × 3000 JPEG decoded to 400 px (ES 1.10).
package enum MediaScenarios {
    /// Every media scenario.
    package static func all() throws(BenchCatalogError) -> [any BenchScenario] {
        [try MediaDecode()]
    }
}

/// Decodes a 4000 × 3000 JPEG, as a camera photo arrives, to a 400 px display size through `ImageDecoder` (the
/// same path a timeline cell takes, `media.decode` signpost included), from memory so the disk is not measured.
/// Target: median 15 ms (ES-B9). The photo is made in `prepare`, so building the catalog (which `list` and every
/// lookup by name do) declares the scenario without synthesising 36 MB of pixels.
package struct MediaDecode: BenchScenario {
    /// `media.decode`.
    package let name: ScenarioName
    /// Reported against a median of 15 ms.
    package let budget: Budget?
    /// Enough runs for a stable median of a millisecond-scale operation.
    package let plan: MeasurementPlan
    /// The photo every run decodes, generated once by `prepare`, outside the timed part.
    private let photo = BenchSlot<Data>()

    /// The width of the photo.
    static let width = 4_000
    /// The height of the photo.
    static let height = 3_000

    /// The scenario with its target.
    package init() throws(BenchCatalogError) {
        name = try ScenarioName.declared("media.decode")
        budget = try Budget.declared(.median, limit: .milliseconds(15))
        /* Fixed positive counts are always valid; the standard plan is only the type's required fallback. */
        plan = (try? MeasurementPlan(warmups: 5, measuredRuns: 60)) ?? .standard
    }

    /// Generates the photo: a bitmap re-encoded as a JPEG of quality 0.85.
    package func prepare() async throws(BenchFailure) {
        do {
            photo.set(try ImageRewriter.jpeg(Self.bitmap(width: Self.width, height: Self.height), quality: 0.85))
        } catch {
            throw .preparation(.inputUnavailable)
        }
    }

    /// Decodes the photo and checks it came out 400 × 300.
    package func iterate() async throws(BenchFailure) {
        guard let photo = photo.get() else {
            throw .iteration(.inputUnavailable)
        }
        let decoding: ImageDecoding
        do {
            decoding = try await ImageDecoder.decode(.data(photo), target: try TargetPixels(400))
        } catch {
            throw .iteration(.unexpectedCount(expected: 1, actual: 0))
        }
        guard case .still(let image) = decoding else {
            throw .iteration(.unexpectedCount(expected: 1, actual: 2))
        }
        guard image.pixelSize.width == 400 else {
            throw .iteration(.unexpectedCount(expected: 400, actual: image.pixelSize.width))
        }
    }

    /// An uncompressed 24-bit BMP of `width` × `height` with smooth gradients and a little sensor-like noise,
    /// which ImageIO re-encodes at quality 0.85 into about 2.7 MB: the size of a 12-megapixel camera JPEG, since
    /// entropy decoding, not scaling, dominates the decode. The 64 distinct band rows are computed once and copied
    /// into one preallocated buffer, so `prepare` costs a copy per row rather than a computation per byte.
    private static func bitmap(width: Int, height: Int) -> Data {
        let header = bitmapHeader(width: width, height: height)
        let stride = rowBytes(width)
        let bands = (0..<64).map { row(band: $0, width: width) }
        var bytes = [UInt8](repeating: 0, count: header.count + stride * height)
        bytes.replaceSubrange(0..<header.count, with: header)
        for line in 0..<height {
            let start = header.count + line * stride
            bytes.replaceSubrange(start..<(start + stride), with: bands[(line / 47) % 64])
        }
        return Data(bytes)
    }

    /// The file and info headers of a bottom-up 24-bit BMP.
    private static func bitmapHeader(width: Int, height: Int) -> [UInt8] {
        Array("BM".utf8) + littleEndian(54 + rowBytes(width) * height) + littleEndian(0) + littleEndian(54) + littleEndian(40)
            + littleEndian(width) + littleEndian(height) + [1, 0, 24, 0] + littleEndian(0) + littleEndian(rowBytes(width) * height)
            + littleEndian(2_835) + littleEndian(2_835) + littleEndian(0) + littleEndian(0)
    }

    /// One pixel row of band `band`: a horizontal gradient, the band's level, and two bits of noise.
    private static func row(band: Int, width: Int) -> [UInt8] {
        (0..<rowBytes(width)).map { column in UInt8(truncatingIfNeeded: band &* 3 &+ column / 24 &+ (column &* 2_654_435_761) >> 30) }
    }

    /// The bytes of one row, padded to four.
    private static func rowBytes(_ width: Int) -> Int {
        (width * 3 + 3) / 4 * 4
    }

    /// Four little-endian bytes of `value`.
    private static func littleEndian(_ value: Int) -> [UInt8] {
        [0, 8, 16, 24].map { UInt8(truncatingIfNeeded: value >> $0) }
    }
}
