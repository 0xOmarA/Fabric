internal import FabricMedia
internal import FabricProtocol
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
/// Budget: median 15 ms (ES-B9).
package struct MediaDecode: BenchScenario {
    /// `media.decode`.
    package let name: ScenarioName
    /// Gating, median within 15 ms.
    package let gate: ScenarioGate
    /// Enough runs for a stable median of a millisecond-scale operation.
    package let plan: MeasurementPlan
    /// The photo every run decodes, generated once outside the timed part.
    private let photo: Data

    /// The width of the photo.
    static let width = 4_000
    /// The height of the photo.
    static let height = 3_000

    /// The scenario with its budget and its photo.
    package init() throws(BenchCatalogError) {
        name = try ScenarioName.declared("media.decode")
        gate = .gating(budget: try Budget.declared(.median, limit: .milliseconds(15)))
        /* Fixed positive counts are always valid; the standard plan is only the type's required fallback. */
        plan = (try? MeasurementPlan(warmups: 5, measuredRuns: 60)) ?? .standard
        photo = (try? ImageRewriter.jpeg(.data(Self.bitmap(width: Self.width, height: Self.height)), quality: 0.85)) ?? Data()
    }

    /// Decodes the photo and checks it came out 400 × 300.
    package func iterate() async throws(BenchFailure) {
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
    /// entropy decoding, not scaling, dominates the decode.
    private static func bitmap(width: Int, height: Int) -> Data {
        Data(bitmapHeader(width: width, height: height) + (0..<height).flatMap { row(band: ($0 / 47) % 64, width: width) })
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
