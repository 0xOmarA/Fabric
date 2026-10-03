import CoreText
import Foundation
import Testing

@testable import FabricTextLayout

/// Every range FabricTextLayout hands out lies on grapheme-cluster boundaries of the text it indexes (ES 1.7.8,
/// C97): line ranges, interactive regions, hit-test results and snapped selections.
///
/// Oracle: the standard library's `String.Index` view of the laid-out string (extended grapheme clusters, UAX #29),
/// the definition every user-visible string operation in Fabric uses (RENDER-08); the implementation computes its
/// boundaries separately by summing cluster lengths, and Core Text's own break suggestions are the input being
/// corrected. Weaker oracle: no third-party counterpart lays out text (ES 4.2).
struct GraphemeSnappingTests {
    /// Cluster-heavy texts at widths down to 8 pt (narrower than one emoji, so Core Text is forced to suggest
    /// breaks inside clusters) never yield a typeset `CTLine`, line range, region, hit-test index or snapped range
    /// that splits a cluster; each line's reported range is the range Core Text typeset, and a snapped range always
    /// contains the raw range it came from.
    @Test func graphemeSnappedRangesNeverSplitClusters() throws {
        // Arrange
        var random = SeededGenerator(seed: 0x6EA9_2026)
        let inputs = LayoutCorpus.inputs(seed: 0xC1A5_2026, count: 600).filter { $0.utf8.count < 4_096 } + LayoutFixtures.varied
        let requests = try inputs.flatMap { html in try [8, 30, 120].map { try LayoutFixtures.request(html: html, width: $0) } }

        // Act
        let findings = requests.flatMap { request -> [String] in
            let prepared = TextLayoutEngine.preparedText(for: request)
            let text = prepared.attributedString.string
            let boundaries = LayoutFixtures.clusterBoundaries(of: text)
            let length = text.utf16.count
            let rawRanges = (0..<20).map { _ -> Range<Int> in
                let first = Int.random(in: -2...(length + 2), using: &random)
                let second = Int.random(in: -2...(length + 2), using: &random)
                return min(first, second)..<max(first, second)
            }
            let points = (0..<20).map { _ in
                LayoutPoint(x: Double.random(in: -10...700, using: &random), y: Double.random(in: -10...(prepared.size.height + 10), using: &random))
            }
            let typeset = prepared.lines.map { line in
                let range = CTLineGetStringRange(line.line)
                return range.location..<(range.location + range.length)
            }
            let reported = prepared.lines.map(\.range) + prepared.interactiveRegions.map(\.range) + rawRanges.map { prepared.snapped($0) }
                + points.map { prepared.range(from: $0, to: LayoutPoint(x: 0, y: 0)) }
            let split = (typeset + reported.map(\.utf16Range)).filter { !boundaries.contains($0.lowerBound) || !boundaries.contains($0.upperBound) }
                .map { "range \($0) splits a cluster" }
            let mismatched = zip(typeset, prepared.lines).filter { $0 != $1.range.utf16Range }.map { "line \($0.0) reported as \($0.1.range.utf16Range)" }
            let uncovered = rawRanges.filter { raw in
                let lower = min(max(raw.lowerBound, 0), length)
                let upper = min(max(raw.upperBound, 0), length)
                let snapped = prepared.snapped(raw).utf16Range
                return !(snapped.lowerBound <= lower && snapped.upperBound >= upper)
            }.map { "snapped range does not contain \($0)" }
            let emptyLines = prepared.lines.filter(\.range.isEmpty).map { _ in "empty line" }
            return split + mismatched + uncovered + emptyLines
        }

        // Assert
        #expect(findings.isEmpty, "\(findings.count) findings, first: \(findings.prefix(5).joined(separator: "; "))")
        #expect(requests.count > 1_500)
    }

    /// A break suggestion that lands inside a ZWJ family is moved past the whole family, and one that lands
    /// between the halves of `\r\n` keeps the pair together.
    @Test func lineEndMovesSplitSuggestionPastTheCluster() {
        // Arrange
        let family = "\u{1F468}\u{200D}\u{1F469}\u{200D}\u{1F467}"
        let text = "a" + family + "b\r\nc"
        let boundaries = GraphemeBoundaries(text)
        let familyEnd = 1 + family.utf16.count

        // Act
        let insideFamily = boundaries.lineEnd(start: 0, suggestedCount: 3, limit: boundaries.length)
        let insideCRLF = boundaries.lineEnd(start: familyEnd, suggestedCount: 2, limit: boundaries.length)
        let zeroSuggestion = boundaries.lineEnd(start: 1, suggestedCount: 0, limit: boundaries.length)

        // Assert
        #expect(insideFamily == familyEnd)
        #expect(insideCRLF == familyEnd + 3)
        #expect(zeroSuggestion == familyEnd)
    }

    /// Snapping widens a range that starts after a base letter and ends inside a flag to whole clusters, and
    /// clamps a range that runs outside the text.
    @Test func snappingWidensToWholeClustersAndClampsToTheText() {
        // Arrange
        let text = "e\u{301}x\u{1F1E9}\u{1F1EA}"
        let boundaries = GraphemeBoundaries(text)

        // Act
        let widened = boundaries.snap(1..<4).utf16Range
        let clamped = boundaries.snap(-5..<99).utf16Range

        // Assert
        #expect(widened == 0..<7)
        #expect(clamped == 0..<7)
    }
}
