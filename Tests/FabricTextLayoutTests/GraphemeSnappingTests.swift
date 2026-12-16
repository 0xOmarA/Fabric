import CoreText
import FabricTestTime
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
    /// The widths every input is laid out at: 8 pt is narrower than one emoji, so Core Text is forced to suggest
    /// breaks inside clusters.
    static let widths = [8, 30, 120]
    /// The number of corpus inputs drawn for the snapping test (those of 4 KiB and more are left out).
    static let corpusCount = 600
    /// The input quarters each width runs in.
    static let quarters = 4

    /// The snapping corpus: the corpus inputs under 4 KiB, then the varied shapes, each with its index in the
    /// corpus (the varied shapes follow the corpus indices), and the quarter of them `quarter` names.
    static func inputs(quarter: Int) -> [IndexedInput] {
        let corpus = LayoutCorpus.inputs(seed: 0xC1A5_2026, indices: LayoutCorpus.slice(quarter, of: quarters, size: corpusCount))
        let start = LayoutCorpus.slice(quarter, of: quarters, size: corpusCount).lowerBound
        let drawn = corpus.enumerated().map { IndexedInput(index: start + $0.offset, html: $0.element) }.filter { $0.html.utf8.count < 4_096 }
        let varied = LayoutFixtures.varied.enumerated().filter { $0.offset % quarters == quarter }
            .map { IndexedInput(index: corpusCount + $0.offset, html: $0.element) }
        return drawn + varied
    }

    /// The four quarters of the snapping corpus at three widths make more than 1,500 layout requests, so the
    /// sharded snapping test below sees as many texts as the corpus promises.
    @Test func snappingCorpusHasMoreThanFifteenHundredRequests() {
        // Arrange
        let quarters = 0..<Self.quarters

        // Act
        let inputs = quarters.flatMap { Self.inputs(quarter: $0) }

        // Assert
        #expect(inputs.count * Self.widths.count > 1_500)
        #expect(Set(inputs.map(\.index)).count == inputs.count)
    }

    /// Cluster-heavy texts at widths down to 8 pt (narrower than one emoji, so Core Text is forced to suggest
    /// breaks inside clusters) never yield a typeset `CTLine`, line range, region, hit-test index or snapped range
    /// that splits a cluster; each line's reported range is the range Core Text typeset, and a snapped range always
    /// contains the raw range it came from. Each case lays out one quarter of the corpus at one width; the random
    /// ranges and points of a text come from the seed, the text's index and the width alone.
    @Test(arguments: GraphemeSnappingTests.widths.indices, 0..<GraphemeSnappingTests.quarters) func graphemeSnappedRangesNeverSplitClusters(width: Int, quarter: Int) throws {
        // Arrange
        let inputs = Self.inputs(quarter: quarter)
        let requests = try inputs.map { input in
            IndexedRequest(index: input.index, request: try LayoutFixtures.request(html: input.html, width: Self.widths[width]))
        }

        // Act
        let findings = requests.flatMap { indexed -> [String] in
            var random = SplitMix64(seed: 0x6EA9_2026, item: indexed.index * Self.widths.count + width)
            let prepared = TextLayoutEngine.preparedText(for: indexed.request)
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
                return line.sourceOffset(at: range.location)..<line.sourceOffset(at: range.location + range.length)
            }
            let reported = prepared.lines.map(\.range) + prepared.interactiveRegions.map(\.range) + rawRanges.map { prepared.snapped($0) }
                + points.map { prepared.range(from: $0, to: LayoutPoint(x: 0, y: 0)) }
            let split = (typeset + reported.map(\.utf16Range)).filter { !boundaries.contains($0.lowerBound) || !boundaries.contains($0.upperBound) }
                .map { "input \(indexed.index): range \($0) splits a cluster" }
            let mismatched = zip(typeset, prepared.lines).filter { $0 != $1.range.utf16Range }
                .map { "input \(indexed.index): line \($0.0) reported as \($0.1.range.utf16Range)" }
            let uncovered = rawRanges.filter { raw in
                let lower = min(max(raw.lowerBound, 0), length)
                let upper = min(max(raw.upperBound, 0), length)
                let snapped = prepared.snapped(raw).utf16Range
                return !(snapped.lowerBound <= lower && snapped.upperBound >= upper)
            }.map { "input \(indexed.index): snapped range does not contain \($0)" }
            let emptyLines = prepared.lines.filter(\.range.isEmpty).map { _ in "input \(indexed.index): empty line" }
            return split + mismatched + uncovered + emptyLines
        }

        // Assert
        #expect(requests.count == inputs.count)
        #expect(findings.isEmpty, "\(findings.count) findings, first: \(findings.prefix(5).joined(separator: "; "))")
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

/// One input of the snapping corpus with its index, which seeds its random ranges and points.
struct IndexedInput {
    /// The index: its corpus index, or the corpus size plus its index among the varied shapes.
    let index: Int
    /// The HTML.
    let html: String
}

/// A layout request of one indexed input at one width.
struct IndexedRequest {
    /// The input's index.
    let index: Int
    /// The request.
    let request: LayoutRequest
}
