package import Foundation

/// The table of DESIGN.md 2.12 as data (`Tests/FabricDesignTests/Fixtures/ReferenceMeasurements.json`): each Slack
/// reference measurement with the tokens it informs and their relation to it, and the colour samples 2.6 cites.
/// Numbers and identifiers only: no image, crop or description of a reference ever enters the repository.
nonisolated package struct ReferenceMeasurements: Sendable, Decodable {
    /// The SM rows.
    package let measurements: [ReferenceMeasurement]
    /// The CR rows.
    package let colours: [ReferenceColour]

    /// Decodes the fixture.
    package static func decode(from data: Data) throws(ReferenceMeasurementsError) -> ReferenceMeasurements {
        do {
            return try JSONDecoder().decode(ReferenceMeasurements.self, from: data)
        } catch {
            throw .malformed(String(describing: error))
        }
    }
}

/// One SM row.
nonisolated package struct ReferenceMeasurement: Sendable, Decodable {
    /// "SM2".
    package let id: String
    /// The reference files, as `area/NNN`.
    package let file: String
    /// The pixel region, for measured rows.
    package let region: String
    /// The tokens the row informs.
    package let checks: [ReferenceCheck]
}

/// One token a row informs.
nonisolated package struct ReferenceCheck: Sendable, Decodable {
    /// What the token is.
    package let kind: ReferenceCheckKind
    /// The token's name: a metric token, a text role, or an avatar side for `avatarRadius`.
    package let name: String
    /// For a metric, which of its numbers; for a weight, the weight's name.
    package let field: ReferenceField?
    /// Fabric's value, which the code must equal.
    package let fabric: Double?
    /// The smallest Slack value.
    package let slackMin: Double?
    /// The largest Slack value.
    package let slackMax: Double?
    /// How the token stands to Slack.
    package let relation: ReferenceRelation
    /// The tolerance (points; a share for `xHeight`).
    package let tolerance: Double
}

/// A check's field: an index into a metric's numbers or a weight's name.
nonisolated package enum ReferenceField: Sendable, Decodable, Equatable {
    /// The index of a metric token's number.
    case index(Int)
    /// A weight's name.
    case weight(String)

    /// Decodes either form.
    package init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let index = try? container.decode(Int.self) {
            self = .index(index)
        } else {
            self = .weight(try container.decode(String.self))
        }
    }
}

/// What a reference check reads.
nonisolated package enum ReferenceCheckKind: String, Sendable, Decodable {
    /// A metric token's number.
    case metric
    /// A share of the window, in percent (the search field).
    case percent
    /// A text role's size.
    case fontSize
    /// A text role's weight.
    case fontWeight
    /// C28's radius at a side.
    case avatarRadius
}

/// 2.12's relation column.
nonisolated package enum ReferenceRelation: String, Sendable, Decodable {
    /// The token equals Slack's value within the tolerance.
    case equal
    /// The token converts a Lato size to SF Pro by x-height (SM1).
    case xHeight
    /// The system draws it.
    case system
    /// Fabric departs on purpose; the token equals the Fabric column exactly.
    case deviation
}

/// One CR row.
nonisolated package struct ReferenceColour: Sendable, Decodable {
    /// "CR1".
    package let id: String
    /// The reference files.
    package let file: String
    /// The region.
    package let region: String
    /// The samples, `#RRGGBB`.
    package let samples: [String]
    /// The mode whose drift limit the first samples fall under.
    package let mode: DriftMode?
    /// The limit: a region of 2.6.13 or `neutral`.
    package let limit: String?
    /// How many of the samples the limit covers (the rest are edges or text the row also records).
    package let limitSamples: Int?
}

/// Why the fixture could not be read.
nonisolated package enum ReferenceMeasurementsError: Error, Sendable, Equatable {
    /// The JSON does not decode; the reason.
    case malformed(String)
}
