package import Foundation

/// The reference measurements of DESIGN.md 2.12 as data (`Tests/FabricDesignTests/Fixtures/ReferenceMeasurements.json`,
/// numbers only, no images), which `tokensMatchReferenceMeasurements` compares with the tokens and
/// `referenceMeasurementsReproduceFromOwnerCaptures` re-measures from the owner's captures when they are present.
///
/// Each row names its capture by the file's number ("09", "50a"), the checks that tie it to Fabric's tokens, and,
/// where the row lists them, the pixels to sample and the edges to find in the capture's own 2x grid.
///
/// ```swift
/// let table = try ReferenceMeasurements.decode(from: Data(contentsOf: fixture))
/// for row in table.rows { ... }
/// ```
nonisolated package struct ReferenceMeasurements: Sendable, Decodable {
    /// The rows, M1 to M71.
    package let rows: [ReferenceRow]

    /// The table decoded from the fixture's JSON.
    package static func decode(from data: Data) throws(ReferenceMeasurementsError) -> ReferenceMeasurements {
        do {
            return try JSONDecoder().decode(ReferenceMeasurements.self, from: data)
        } catch {
            throw .malformed(String(describing: error))
        }
    }
}

/// One row of DESIGN.md 2.12.
nonisolated package struct ReferenceRow: Sendable, Decodable {
    /// "M1" to "M71".
    package let id: String
    /// The capture's number ("09", "50a").
    package let file: String
    /// What the row says about Fabric's tokens.
    package let checks: [ReferenceCheck]
    /// Pixels whose colour the capture must show.
    package let samples: [CaptureSample]
    /// Edges the capture must show.
    package let spans: [CaptureSpan]

    /// The JSON keys.
    private enum CodingKeys: String, CodingKey {
        /// `id`.
        case id
        /// `file`.
        case file
        /// `checks`.
        case checks
        /// `samples`.
        case samples
        /// `spans`.
        case spans
    }

    /// Decodes a row; `samples` and `spans` may be left out.
    package init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        file = try container.decode(String.self, forKey: .file)
        checks = try container.decode([ReferenceCheck].self, forKey: .checks)
        samples = try container.decodeIfPresent([CaptureSample].self, forKey: .samples) ?? []
        spans = try container.decodeIfPresent([CaptureSpan].self, forKey: .spans) ?? []
    }
}

/// One statement a row makes about a token.
nonisolated package enum ReferenceCheck: Sendable, Decodable {
    /// A one-number metric equals the measurement within a tolerance in points.
    case metric(token: String, measured: Double, tolerance: Double)
    /// A two-number size equals the measurement within a tolerance in points.
    case size(token: String, width: Double, height: Double, tolerance: Double)
    /// A text role has this size and weight (the "size" tolerance: CoreText widths separate neighbouring sizes).
    case font(role: String, points: Double, weight: String)
    /// A colour role, resolved in an appearance and optionally composited over another role, is within ΔE of a hex.
    case colour(role: String, appearance: String, over: String?, hex: String, deltaE: Double)
    /// A role is the named AppKit colour (rows whose colour is rendered by vibrancy or glass: "role").
    case system(role: String, named: String)
    /// A role is a system material.
    case material(name: String)
    /// A symbol role is the named SF Symbol.
    case symbol(role: String, name: String)
    /// A value Fabric computes from its tokens (a one-line bubble's height, the tail's lowest point) equals the
    /// measurement within a tolerance.
    case derived(name: String, measured: Double, tolerance: Double)
    /// The sent gradient's model at a point of the visible transcript is within ΔE of the sampled colour.
    case gradient(y: Double, visibleHeight: Double, hex: String, deltaE: Double)

    /// The JSON keys.
    private enum CodingKeys: String, CodingKey {
        /// The check's kind.
        case kind
        /// A token's name.
        case token
        /// A role's name.
        case role
        /// A measured number.
        case measured
        /// A tolerance.
        case tolerance
        /// A width.
        case width
        /// A height.
        case height
        /// A size in points.
        case points
        /// A weight.
        case weight
        /// An appearance.
        case appearance
        /// A role composited under.
        case over
        /// A hex colour.
        case hex
        /// A ΔE tolerance.
        case deltaE
        /// A name.
        case name
        /// A system colour's name.
        case named
        /// A y position.
        case y
        /// A visible height.
        case visibleHeight
    }

    /// Decodes a check by its `kind`.
    package init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        switch try c.decode(String.self, forKey: .kind) {
        case "metric":
            self = .metric(
                token: try c.decode(String.self, forKey: .token), measured: try c.decode(Double.self, forKey: .measured),
                tolerance: try c.decode(Double.self, forKey: .tolerance))
        case "size":
            self = .size(
                token: try c.decode(String.self, forKey: .token), width: try c.decode(Double.self, forKey: .width),
                height: try c.decode(Double.self, forKey: .height), tolerance: try c.decode(Double.self, forKey: .tolerance))
        case "font":
            self = .font(
                role: try c.decode(String.self, forKey: .role), points: try c.decode(Double.self, forKey: .points),
                weight: try c.decode(String.self, forKey: .weight))
        case "colour":
            self = .colour(
                role: try c.decode(String.self, forKey: .role), appearance: try c.decode(String.self, forKey: .appearance),
                over: try c.decodeIfPresent(String.self, forKey: .over), hex: try c.decode(String.self, forKey: .hex),
                deltaE: try c.decode(Double.self, forKey: .deltaE))
        case "system":
            self = .system(role: try c.decode(String.self, forKey: .role), named: try c.decode(String.self, forKey: .named))
        case "material":
            self = .material(name: try c.decode(String.self, forKey: .name))
        case "symbol":
            self = .symbol(role: try c.decode(String.self, forKey: .role), name: try c.decode(String.self, forKey: .name))
        case "derived":
            self = .derived(
                name: try c.decode(String.self, forKey: .name), measured: try c.decode(Double.self, forKey: .measured),
                tolerance: try c.decode(Double.self, forKey: .tolerance))
        case "gradient":
            self = .gradient(
                y: try c.decode(Double.self, forKey: .y), visibleHeight: try c.decode(Double.self, forKey: .visibleHeight),
                hex: try c.decode(String.self, forKey: .hex), deltaE: try c.decode(Double.self, forKey: .deltaE))
        case let other:
            throw DecodingError.dataCorruptedError(forKey: .kind, in: c, debugDescription: "unknown check kind \(other)")
        }
    }
}

/// A pixel of a capture and the colour the row says it shows.
nonisolated package struct CaptureSample: Sendable, Decodable {
    /// The capture's number, when it differs from the row's.
    package let file: String?
    /// The pixel's column in the capture's 2x grid.
    package let x: Int
    /// The pixel's row in the capture's 2x grid.
    package let y: Int
    /// The colour the row lists, `RRGGBB` in sRGB.
    package let hex: String
    /// The ΔE tolerance.
    package let deltaE: Double
}

/// An element's extent along one axis of a capture: its two edges, and the size in points they give.
nonisolated package struct CaptureSpan: Sendable, Decodable {
    /// The capture's number, when it differs from the row's.
    package let file: String?
    /// The axis the edges lie on.
    package let axis: CaptureAxis
    /// The first pixel inside the element.
    package let from: Int
    /// The last pixel inside the element.
    package let to: Int
    /// The other coordinate of the scan line.
    package let at: Int
    /// The size in points the edges give.
    package let points: Double
    /// The tolerance in points.
    package let tolerance: Double
}

/// The axis of a capture span.
nonisolated package enum CaptureAxis: String, Sendable, Decodable {
    /// Across.
    case x
    /// Down.
    case y
}

/// Why the reference measurements could not be read.
nonisolated package enum ReferenceMeasurementsError: Error, Sendable, Equatable {
    /// The JSON does not match the table's form.
    case malformed(String)
}
