import FabricRichText
import Testing

@testable import FabricTextLayout

/// ES-B8's gating count (CR-W14-57): measuring a typical message is one Core Text typesetting, its formulas are set
/// once each, and the thread's fonts are made once, so a later measurement on the same thread creates none. The
/// microseconds the median takes stay a release-report figure (`layout.measure`, `layout.measure.maths`).
struct LayoutWorkTests {
    /// A typical message at 600 pt, plain and with the two formulas of `layout.measure.maths`, measured twice in a row
    /// on one thread: each measurement typesets the text once and each formula once, and the second creates no font.
    @Test(arguments: TypicalMessage.allCases)
    func measuringATypicalMessageTypesetsItOnceAndMakesNoFontAfterTheFirst(message: TypicalMessage) throws {
        // Arrange
        let request = LayoutRequest(
            document: RichContent.document(html: message.html), width: try LayoutWidth(points: 600), style: .standard, names: NoMentionNames(),
            details: .allCollapsed)
        let first = LayoutWorkCounts()
        let second = LayoutWorkCounts()

        // Act
        let measured = TextLayoutEngine.measurement(of: request, meter: first)
        let again = TextLayoutEngine.measurement(of: request, meter: second)

        // Assert
        #expect(again == measured)
        #expect(first.count(of: .typesetting) == 1)
        #expect(first.count(of: .formulaTypesetting) == message.formulas)
        #expect(second.count(of: .typesetting) == 1)
        #expect(second.count(of: .formulaTypesetting) == message.formulas)
        #expect(second.count(of: .fontCreation) == 0)
    }

    /// A batch measured off the main actor counts its work on the meter it was given, across its parallel chunks: one
    /// typesetting per request, and none on a meter it was not given.
    @Test func batchMeasurementCountsOneTypesettingPerRequestOnItsOwnMeter() async throws {
        // Arrange
        let requests = try (0..<12).map { index in
            LayoutRequest(
                document: RichContent.document(plainBody: "message \(index) of a batch"), width: try LayoutWidth(points: 600), style: .standard,
                names: NoMentionNames(), details: .allCollapsed)
        }
        let batch = LayoutWorkCounts()
        let other = LayoutWorkCounts()

        // Act
        let measured = await TextLayoutEngine.measure(requests, meter: batch)
        let prepared = await TextLayoutEngine.prepare(Array(requests.prefix(3)), meter: batch)

        // Assert
        #expect(measured.count == requests.count)
        #expect(prepared.count == 3)
        #expect(batch.count(of: .typesetting) == requests.count + 3)
        #expect(other.count(of: .typesetting) == 0)
    }
}

/// The messages of ES-B8's two scenarios.
enum TypicalMessage: String, CaseIterable, Sendable, CustomTestStringConvertible {
    /// `layout.measure`: a pill, styles, two links, inline code and a line break.
    case text
    /// `layout.measure.maths`: a sentence with two inline formulas.
    case maths

    /// The message's HTML.
    var html: String {
        switch self {
        case .text:
            """
            Hey <a href="https://matrix.to/#/@alice:example.org">Alice</a>, the <b>build</b> is <i>green</i> again, see \
            <a href="https://ci.example.org/runs/1234">run 1234</a> and <code>make test</code>.<br>Thanks &amp; cheers!
            """
        case .maths:
            """
            The roots are <span data-mx-maths="x = \\frac{-b \\pm \\sqrt{b^2-4ac}}{2a}">x = (-b ± √(b²-4ac))/2a</span>, \
            and <span data-mx-maths="e^{i\\pi} + 1 = 0">e<sup>iπ</sup> + 1 = 0</span> as always.
            """
        }
    }

    /// The formulas the maths typesetter sets in it.
    var formulas: Int {
        switch self {
        case .text: 0
        case .maths: 2
        }
    }

    /// The name in test results.
    var testDescription: String {
        rawValue
    }
}
