import Foundation
import Testing

@testable import FabricTextLayout

/// Layout is total over the seeded 10,000-input corpus of ES 1.7.9 (C97 part), run in shards: every input lays out,
/// and the result keeps the invariants drawing and hit-testing rely on.
struct FuzzTests {
    /// The corpus size of ES 1.7.9.
    static let corpusSize = 10_000
    /// The shards the corpus's ordinary inputs run in, about 244 each dealt round-robin: 41 shares no factor with the
    /// corpus's period of 500, so the 1,000-deep nests at the start of each period spread over different shards.
    static let corpusShards = 41
    /// The corpus's period: each period starts with a 64 KiB body.
    static let corpusPeriod = 500

    /// Every case of the corpus: the 41 shards of ordinary inputs, then each 64 KiB body on its own, the one input
    /// whose two layouts take a large part of a second in a debug build, so every case stays well under a second.
    static let corpusParts =
        (0..<corpusShards).map(LayoutCorpusPart.shard) + stride(from: 0, to: corpusSize, by: corpusPeriod).map(LayoutCorpusPart.body)

    /// The corpus indices of `part`.
    static func indices(of part: LayoutCorpusPart) -> [Int] {
        switch part {
        case .shard(let shard): LayoutCorpus.dealt(shard, of: corpusShards, size: corpusSize).filter { !$0.isMultiple(of: corpusPeriod) }
        case .body(let index): [index]
        }
    }

    /// The parts hold every index of the corpus exactly once, so the test below lays out every input the whole-corpus
    /// run laid out, and no part holds a 64 KiB body beside other inputs.
    @Test func corpusShardsCoverEveryInputOnce() {
        // Arrange
        let parts = Self.corpusParts

        // Act
        let indices = parts.map(Self.indices(of:))
        let covered = indices.flatMap { $0 }

        // Assert
        #expect(covered.sorted() == Array(0..<Self.corpusSize))
        #expect(covered.count == Self.corpusSize)
        #expect(indices.allSatisfy { part in part.count == 1 || !part.contains { $0.isMultiple(of: Self.corpusPeriod) } })
        #expect(parts.count == 61)
    }

    /// Every input of the part yields finite geometry, lines that tile the text without gaps or overlaps (only a
    /// rule's separator lies outside every line), regions inside the text, and a batch measurement equal to the
    /// prepared text's.
    @Test(arguments: FuzzTests.corpusParts) func fuzzCorpusLaysOutWithConsistentGeometry(part: LayoutCorpusPart) async throws {
        // Arrange
        let indices = Self.indices(of: part)
        let requests = try LayoutCorpus.inputs(seed: 0xF022_7E57, indices: indices).map { try LayoutFixtures.request(html: $0, width: 320) }

        // Act
        let measured = await TextLayoutEngine.measure(requests)
        let findings = zip(zip(indices, requests), measured).flatMap { pair, measurement in
            Self.violations(of: TextLayoutEngine.preparedText(for: pair.1), measured: measurement).map { "input \(pair.0): \($0)" }
        }

        // Assert
        #expect(measured.count == indices.count)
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

/// One case of the layout corpus.
enum LayoutCorpusPart: Sendable, CustomTestStringConvertible {
    /// A shard of the ordinary inputs, by number.
    case shard(Int)
    /// One 64 KiB body, by its corpus index.
    case body(Int)

    /// `shard 3` or `body 1500`, naming the case in the test report.
    var testDescription: String {
        switch self {
        case .shard(let shard): "shard \(shard)"
        case .body(let index): "body \(index)"
        }
    }
}
