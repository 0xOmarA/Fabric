internal import FabricRichText

/// The FabricRichText scenarios of ES-B7 (`richtext.parse`): HTML to `RichDocument` for a typical message and
/// for a 64 KiB worst case (ES 1.10).
package enum RichTextScenarios {
    /// Both scenarios.
    package static func all() throws(BenchCatalogError) -> [any BenchScenario] {
        [try RichTextParse(), try RichTextParseWorstCase()]
    }
}

/// Parses a typical formatted message: a pill, styles, links, inline code and a line break, about 250 bytes.
/// Budget: median 20 µs (ES-B7).
package struct RichTextParse: BenchScenario {
    /// `richtext.parse`.
    package let name: ScenarioName
    /// Gating, median within 20 µs.
    package let gate: ScenarioGate
    /// Enough single-message runs for a stable median of a microsecond-scale operation.
    package let plan: MeasurementPlan

    /// The message every run parses.
    static let html = """
        Hey <a href="https://matrix.to/#/@alice:example.org">Alice</a>, the <b>build</b> is <i>green</i> again, see \
        <a href="https://ci.example.org/runs/1234">run 1234</a> and <code>make test</code>.<br>Thanks &amp; cheers!
        """

    /// The scenario with its budget.
    package init() throws(BenchCatalogError) {
        name = try ScenarioName.declared("richtext.parse")
        gate = .gating(budget: try Budget.declared(.median, limit: .microseconds(20)))
        /* Fixed positive counts are always valid; the standard plan is only the type's required fallback. */
        plan = (try? MeasurementPlan(warmups: 50, measuredRuns: 2_000)) ?? .standard
    }

    /// Parses the message and checks it became one paragraph.
    package func iterate() async throws(BenchFailure) {
        let blocks = RichContent.document(html: Self.html).blocks.count
        guard blocks == 1 else {
            throw .iteration(.unexpectedCount(expected: 1, actual: blocks))
        }
    }
}

/// Parses a 64 KiB formatted body of nested lists, tables, quotes, spans and entities, the largest event the
/// spec allows. Budget: p99 within 5 ms (ES-B7).
package struct RichTextParseWorstCase: BenchScenario {
    /// `richtext.parse64KiB`.
    package let name: ScenarioName
    /// Gating, p99 within 5 ms.
    package let gate: ScenarioGate
    /// The 64 KiB body.
    private let html: String

    /// One repeated unit of the body: every construct the sanitiser handles, nested.
    static let unit = """
        <blockquote><ul><li><b>bold <i>italic <u>under</u></i></b> &lt;tag&gt; &amp; &#x1F600; \
        <a href="https://example.org/a_(b)">link</a> @bob:example.org</li><li><span data-mx-spoiler="why">\
        <font color="#ff0000">red</font></span> <code>x &lt; y</code></li></ul><table><tr><td>a</td><td>b</td></tr>\
        </table><p>www.example.org/page.</p></blockquote>
        """

    /// The scenario with its budget and body.
    package init() throws(BenchCatalogError) {
        name = try ScenarioName.declared("richtext.parse64KiB")
        gate = .gating(budget: try Budget.declared(.p99, limit: .milliseconds(5)))
        let repeats = 65_536 / Self.unit.utf8.count
        html = String(repeating: Self.unit, count: repeats)
    }

    /// Parses the body and checks every unit survived as a quote.
    package func iterate() async throws(BenchFailure) {
        let expected = 65_536 / Self.unit.utf8.count
        let blocks = RichContent.document(html: html).blocks.count
        guard blocks == expected else {
            throw .iteration(.unexpectedCount(expected: expected, actual: blocks))
        }
    }
}
