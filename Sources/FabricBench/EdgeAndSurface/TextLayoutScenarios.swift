internal import FabricRichText
internal import FabricTextLayout

/// The FabricTextLayout scenarios of ES-B8: measuring a typical message at 600 pt (`layout.measure`), and a typical
/// message with formulas the maths typesetter sets (`layout.measure.maths`, W12.6) (ES 1.10).
package enum TextLayoutScenarios {
    /// Every text layout scenario.
    package static func all() throws(BenchCatalogError) -> [any BenchScenario] {
        [try LayoutMeasure(), try LayoutMeasureMaths()]
    }
}

/// Measures a typical message, the one ES-B7 parses (a pill, styles, two links, inline code and a line break), in
/// a 600 pt column: building the attributed string, typesetting it and locating its interactive regions, with the
/// thread's fonts already created, as for every item after a thread's first. Budget: median 60 µs (ES-B8).
package struct LayoutMeasure: BenchScenario {
    /// `layout.measure`.
    package let name: ScenarioName
    /// Reported against a median of 60 µs.
    package let budget: Budget?
    /// Enough single-message runs for a stable median of a microsecond-scale operation.
    package let plan: MeasurementPlan
    /// The request every run measures, parsed once outside the timed part.
    private let request: LayoutRequest

    /// The scenario with its budget and its parsed message.
    package init() throws(BenchCatalogError) {
        name = try ScenarioName.declared("layout.measure")
        budget = try Budget.declared(.median, limit: .microseconds(60))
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

/// Measures a typical maths message in a 600 pt column: a sentence with two inline formulas (a fraction with a root
/// and scripts, and a superscript group), each parsed, typeset and reserved in the text, with the thread's fonts and
/// glyph runs already made, as for every maths message after a thread's first. Reported against ES-B8's median of
/// 60 µs, so a release report shows what formulas add to a message's measurement.
package struct LayoutMeasureMaths: BenchScenario {
    /// The message every run measures.
    package static let html = """
        The roots are <span data-mx-maths="x = \\frac{-b \\pm \\sqrt{b^2-4ac}}{2a}">x = (-b ± √(b²-4ac))/2a</span>, \
        and <span data-mx-maths="e^{i\\pi} + 1 = 0">e<sup>iπ</sup> + 1 = 0</span> as always.
        """

    /// `layout.measure.maths`.
    package let name: ScenarioName
    /// Reported against a median of 60 µs.
    package let budget: Budget?
    /// Enough single-message runs for a stable median of a microsecond-scale operation.
    package let plan: MeasurementPlan
    /// The request every run measures, parsed once outside the timed part.
    private let request: LayoutRequest

    /// The scenario with its budget and its parsed message.
    package init() throws(BenchCatalogError) {
        name = try ScenarioName.declared("layout.measure.maths")
        budget = try Budget.declared(.median, limit: .microseconds(60))
        /* Fixed positive counts are always valid; the standard plan is only the type's required fallback. */
        plan = (try? MeasurementPlan(warmups: 50, measuredRuns: 2_000)) ?? .standard
        /* 600 is inside LayoutWidth.range, so the narrowest width is only the type's required fallback. */
        let width = (try? LayoutWidth(points: 600)) ?? .narrowest
        request = LayoutRequest(
            document: RichContent.document(html: Self.html), width: width, style: .standard, names: NoMentionNames(),
            details: .allCollapsed)
    }

    /// Measures the message and checks it laid out on its one line, both formulas typeset (so no fallback text grew
    /// it to two), with no interactive regions.
    package func iterate() async throws(BenchFailure) {
        let measurement = TextLayoutEngine.measurement(of: request)
        guard measurement.lineCount == 1 else {
            throw .iteration(.unexpectedCount(expected: 1, actual: measurement.lineCount))
        }
        guard measurement.interactiveRegions.isEmpty else {
            throw .iteration(.unexpectedCount(expected: 0, actual: measurement.interactiveRegions.count))
        }
    }
}
