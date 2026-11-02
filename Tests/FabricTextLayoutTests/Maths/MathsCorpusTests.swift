import Testing

@testable import FabricTextLayout

/// The specification's example and a corpus of formulas as people send them in real rooms, each typeset to a golden
/// dump of its box: every glyph run with its size and position, every rule and every stroke (W12.6).
///
/// Weaker oracle: no counterpart typesets maths (tuwunel and the Python peers carry `data-mx-maths` as text), so the
/// goldens are the typesetter's own output, reviewed once against TeX's rendering of the same sources when they were
/// recorded; the test catches any later change to a placement, a size or a spacing.
struct MathsCorpusTests {
    /// One corpus formula.
    struct Case: Sendable, CustomTestStringConvertible {
        /// The `data-mx-maths` source.
        let source: String
        /// Inline (`span`) or block (`div`).
        let mode: MathsMode
        /// The dump of its box at 13 points.
        let golden: String

        /// The source, as the test's argument label.
        var testDescription: String { source }
    }

    /// The corpus: the specification's example (`instant_messaging.md`, Mathematical messages) first.
    static let corpus: [Case] = MathsCorpusGoldens.cases

    /// Each formula typesets to its golden dump.
    @Test(arguments: corpus) func mathsCorpusMatchesGoldens(_ entry: Case) throws {
        // Arrange
        let source = entry.source

        // Act
        let box = try MathsProbe.box(source, mode: entry.mode)

        // Assert
        let dump = MathsDump.of(box)
        #expect(dump == entry.golden, "golden for \(source):\n\(dump)")
    }
}

/// A text dump of a box, positions rounded to a tenth of a point.
enum MathsDump {
    /// The dump of `box`: its extent, then one line per item in drawing order.
    static func of(_ box: MathsBox) -> String {
        let header = "box w=\(number(box.width)) h=\(number(box.height)) d=\(number(box.depth))"
        let items = box.items.map { item -> String in
            switch item {
            case .glyphs(let glyphs):
                let scale = glyphs.scaleX == 1 && glyphs.scaleY == 1 ? "" : " scale=\(number(glyphs.scaleX))x\(number(glyphs.scaleY))"
                return "g \(glyphs.text.unicodeScalars.map { String($0.value, radix: 16) }.joined(separator: "+")) s=\(number(glyphs.size)) at=\(number(glyphs.x)),\(number(glyphs.y))\(scale)"
            case .rule(let rule):
                return "r at=\(number(rule.x)),\(number(rule.y)) size=\(number(rule.width))x\(number(rule.height))"
            case .polygon(let points):
                let xs = points.map(\.x)
                let ys = points.map(\.y)
                return "p x=\(number(xs.min() ?? 0))...\(number(xs.max() ?? 0)) y=\(number(ys.min() ?? 0))...\(number(ys.max() ?? 0))"
            }
        }
        return ([header] + items).joined(separator: "\n")
    }

    /// `value` rounded to one decimal, without a negative zero.
    private static func number(_ value: Double) -> String {
        let tenths = Int((value * 10).rounded())
        let magnitude = abs(tenths)
        return "\(tenths < 0 ? "-" : "")\(magnitude / 10).\(magnitude % 10)"
    }
}
