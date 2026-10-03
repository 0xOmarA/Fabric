internal import FabricRichText
internal import FabricTextLayout

/// The FabricTextLayout scenario of ES-B8 (`layout.measure`): measuring a typical message at 600 pt (ES 1.10).
package enum TextLayoutScenarios {
    /// Every text layout scenario.
    package static func all() throws(BenchCatalogError) -> [any BenchScenario] {
        [try LayoutMeasure()]
    }
}

/// Measures a typical message, the one ES-B7 parses (a pill, styles, two links, inline code and a line break), in
/// a 600 pt column: building the attributed string, typesetting it and locating its interactive regions, with the
/// thread's fonts already created, as for every item after a thread's first. Budget: median 60 µs (ES-B8).
package struct LayoutMeasure: BenchScenario {
    /// `layout.measure`.
    package let name: ScenarioName
    /// Gating, median within 60 µs.
    package let gate: ScenarioGate
    /// Enough single-message runs for a stable median of a microsecond-scale operation.
    package let plan: MeasurementPlan
    /// The request every run measures, parsed once outside the timed part.
    private let request: LayoutRequest

    /// The scenario with its budget and its parsed message.
    package init() throws(BenchCatalogError) {
        name = try ScenarioName.declared("layout.measure")
        gate = .gating(budget: try Budget.declared(.median, limit: .microseconds(60)))
        /* Fixed positive counts are always valid; the standard plan is only the type's required fallback. */
        plan = (try? MeasurementPlan(warmups: 50, measuredRuns: 2_000)) ?? .standard
        /* 600 is inside LayoutWidth.range, so the narrowest width is only the type's required fallback. */
        let width = (try? LayoutWidth(points: 600)) ?? .narrowest
        request = LayoutRequest(
            document: RichContent.document(html: RichTextParse.html), width: width, style: .standard, names: NoMentionNames(),
            details: .allCollapsed)
    }

    /// Measures the message and checks it produced its two lines (the text and the line after its `br`) and its
    /// pill and link regions.
    package func iterate() async throws(BenchFailure) {
        let measurement = TextLayoutEngine.measurement(of: request)
        guard measurement.lineCount == 2 else {
            throw .iteration(.unexpectedCount(expected: 2, actual: measurement.lineCount))
        }
        guard measurement.interactiveRegions.count == 2 else {
            throw .iteration(.unexpectedCount(expected: 2, actual: measurement.interactiveRegions.count))
        }
    }
}
