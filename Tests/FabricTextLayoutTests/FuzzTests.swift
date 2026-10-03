import Foundation
import Testing

@testable import FabricTextLayout

/// Layout is total over the seeded 10,000-input corpus of ES 1.7.9 (C97 part): every input lays out, and the
/// result keeps the invariants drawing and hit-testing rely on.
struct FuzzTests {
    /// The corpus size of ES 1.7.9.
    static let corpusSize = 10_000

    /// Every input yields finite geometry, lines that tile the text without gaps or overlaps (only a rule's
    /// separator lies outside every line), regions inside the text, and a batch measurement equal to the prepared
    /// text's.
    @Test func fuzzCorpusLaysOutWithConsistentGeometry() async throws {
        // Arrange
        let requests = try LayoutCorpus.inputs(seed: 0xF022_7E57, count: Self.corpusSize).map { try LayoutFixtures.request(html: $0, width: 320) }

        // Act
        let measured = await TextLayoutEngine.measure(requests)
        let findings = zip(requests, measured).enumerated().flatMap { index, pair in
            Self.violations(of: TextLayoutEngine.preparedText(for: pair.0), measured: pair.1).map { "input \(index): \($0)" }
        }

        // Assert
        #expect(measured.count == Self.corpusSize)
        #expect(findings.isEmpty, "\(findings.count) violations, first: \(findings.prefix(5).joined(separator: "; "))")
    }

    /// The broken invariants of one prepared text.
    private static func violations(of prepared: PreparedText, measured: TextMeasurement) -> [String] {
        let length = prepared.attributedString.length
        let rects = prepared.interactiveRegions.flatMap(\.rects) + prepared.decorations.flatMap(\.rects)
        let lineEnds = zip(prepared.lines, prepared.lines.dropFirst())
        let units = Array(prepared.attributedString.string.utf16)
        let covered = prepared.lines.reduce(into: IndexSet()) { $0.insert(integersIn: $1.range.utf16Range) }
        let uncovered = IndexSet(integersIn: 0..<units.count).subtracting(covered)
        let checks: [(Bool, String)] = [
            (prepared.measurement == measured, "batch measurement differs from the prepared text's"),
            (prepared.size.height.isFinite && prepared.size.height >= 0, "height \(prepared.size.height)"),
            (rects.allSatisfy { [$0.x, $0.y, $0.width, $0.height].allSatisfy(\.isFinite) && $0.width >= 0 && $0.height >= 0 }, "degenerate rectangle"),
            (prepared.lines.allSatisfy { !$0.range.isEmpty && $0.range.upperBound.utf16Offset <= length }, "empty or overlong line"),
            (lineEnds.allSatisfy { $0.range.upperBound <= $1.range.lowerBound }, "lines overlap or run backwards"),
            (lineEnds.allSatisfy { $0.bottom <= $1.top + 0.001 }, "lines overlap vertically"),
            (prepared.lines.allSatisfy { $0.origin.x >= 0 && $0.origin.x <= prepared.size.width }, "line starts outside the column"),
            ((prepared.lines.last?.bottom ?? 0) <= prepared.size.height, "height does not cover the last line"),
            (prepared.interactiveRegions.allSatisfy { $0.range.upperBound.utf16Offset <= length }, "region outside the text"),
            (uncovered.allSatisfy { units[$0] == 0x0A }, "text outside every line other than a rule's separator"),
        ]
        return checks.filter { !$0.0 }.map(\.1)
    }
}
