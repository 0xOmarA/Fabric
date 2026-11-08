import AppKit
import FabricUI
import Foundation
import Testing

/// DESIGN.md 2.12 as data (`Tests/FabricDesignTests/Fixtures/ReferenceMeasurements.json`): every token equals its
/// row's Fabric value, and stands to Slack's value as the row's relation says.
@Suite
struct ReferenceMeasurementTests {
    /// Each SM check: the code's value equals the Fabric column; an `equal` row lies within its tolerance of Slack's
    /// range; an `xHeight` row's SF Pro x-height lies within 4 percent of Slack's Lato x-height at 0.5065 em; a
    /// `system` row (the system draws it, as SM4's search field and SM52's window corner) and a `deviation` row are
    /// checked against the Fabric column alone. Each CR row the drift limits cover lies inside them.
    @Test @MainActor func tokensMatchReferenceMeasurements() throws {
        // Arrange
        let data = try Data(contentsOf: SpecTables.repositoryRoot.appending(path: "Tests/FabricDesignTests/Fixtures/ReferenceMeasurements.json"))
        let table = try ReferenceMeasurements.decode(from: data)
        let limits = FabricTheme.aubergine.driftLimits

        // Act
        var mismatches: [String] = []
        for row in table.measurements {
            for check in row.checks {
                mismatches += Self.mismatches(of: check, in: row.id)
            }
        }
        for colour in table.colours {
            guard let mode = colour.mode, let limit = colour.limit else {
                continue
            }
            for sample in colour.samples.prefix(colour.limitSamples ?? colour.samples.count) {
                let value = SRGBValue(hex: UInt32(sample.dropFirst(), radix: 16) ?? 0)
                let verdict = limit == "neutral" ? limits.neutral.judge(value) : DriftRegion(rawValue: limit).flatMap { limits.limit($0, mode)?.judge(value) }
                if verdict != .admitted {
                    mismatches.append("\(colour.id) \(sample): \(String(describing: verdict))")
                }
            }
        }

        // Assert
        #expect(table.measurements.count == 67 && table.colours.count == 17)
        #expect(table.measurements.flatMap(\.checks).count > 70)
        #expect(mismatches.isEmpty, "\(mismatches)")
    }

    /// The mismatches of one check.
    @MainActor
    static func mismatches(of check: ReferenceCheck, in row: String) -> [String] {
        let code: Double?
        switch check.kind {
        case .metric:
            guard let token = MetricToken(rawValue: check.name), case .index(let index) = check.field ?? .index(0), token.numbers.indices.contains(index) else {
                return ["\(row): no token \(check.name)"]
            }
            code = Double(token.numbers[index])
        case .fontSize:
            guard let role = TextRole(rawValue: check.name) else {
                return ["\(row): no role \(check.name)"]
            }
            code = Double(role.style.pointSize)
        case .fontWeight:
            guard let role = TextRole(rawValue: check.name), case .weight(let weight) = check.field else {
                return ["\(row): no role \(check.name)"]
            }
            return role.style.weight.rawValue == weight ? [] : ["\(row): \(check.name) is \(role.style.weight), not \(weight)"]
        case .avatarRadius:
            code = Double(FabricMetric.avatarRadius(side: CGFloat(Double(check.name) ?? 0)))
        }
        guard let code, let fabric = check.fabric, let low = check.slackMin, let high = check.slackMax else {
            return ["\(row): incomplete check \(check.name)"]
        }
        var found: [String] = []
        if code != fabric {
            found.append("\(row): \(check.name) is \(code), the row says \(fabric)")
        }
        switch check.relation {
        case .equal:
            if fabric < low - check.tolerance || fabric > high + check.tolerance {
                found.append("\(row): \(check.name) \(fabric) outside \(low)...\(high) ± \(check.tolerance)")
            }
        case .xHeight:
            let fabricHeight = Double(NSFont.systemFont(ofSize: CGFloat(fabric)).xHeight)
            let slackHeight = low * 0.5065
            if abs(fabricHeight - slackHeight) / slackHeight > check.tolerance {
                found.append("\(row): x-height \(fabricHeight) against \(slackHeight)")
            }
        case .system, .deviation:
            break
        }
        return found
    }
}
