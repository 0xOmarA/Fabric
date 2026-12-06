import Foundation
import Testing

@testable import FabricTextLayout

/// Layout is total over the seeded 10,000-input corpus of ES 1.7.9 (C97 part), run in shards: every input lays out,
/// and the result keeps the invariants drawing and hit-testing rely on.
struct FuzzTests {
    /// The corpus's seed.
    static let corpusSeed: UInt64 = 0xF022_7E57
    /// The corpus size of ES 1.7.9.
    static let corpusSize = 10_000
    /// The shards the corpus's ordinary inputs run in, about 78 each dealt round-robin: 127 shares no factor with the
    /// corpus's period of 500, so the 1,000-deep nests at the start of each period spread over different shards, and
    /// a shard's two layouts of its inputs stay a small part of a second in a debug build on a loaded machine.
    static let corpusShards = 127
    /// The corpus's period: each period starts with a 64 KiB body.
    static let corpusPeriod = 500

    /// The shard cases, which hold every ordinary input of the corpus.
    static let shardParts = (0..<corpusShards).map(LayoutCorpusPart.shard)
    /// The body cases: each 64 KiB body on its own, the corpus's costliest input, laid out once so its case stays
    /// well under a second in a debug build on a loaded machine.
    static let bodyParts = stride(from: 0, to: corpusSize, by: corpusPeriod).map(LayoutCorpusPart.body)
    /// Every case of the corpus, the shards then the bodies.
    static let corpusParts = shardParts + bodyParts

    /// The corpus indices of `part`.
    static func indices(of part: LayoutCorpusPart) -> [Int] {
        switch part {
        case .shard(let shard): LayoutCorpus.dealt(shard, of: corpusShards, size: corpusSize).filter { !$0.isMultiple(of: corpusPeriod) }
        case .body(let index): [index]
        }
    }

    /// The requests at the corpus indices of `part`, each at a 320-point column.
    static func requests(of part: LayoutCorpusPart) throws -> [LayoutRequest] {
        try LayoutCorpus.inputs(seed: corpusSeed, indices: indices(of: part)).map { try LayoutFixtures.request(html: $0, width: 320) }
    }

    /// The parts hold every index of the corpus exactly once, so the two tests below lay out every input the
    /// whole-corpus run laid out; no shard holds a 64 KiB body and every body is alone in its case.
    @Test func corpusShardsCoverEveryInputOnce() {
        // Arrange
        let parts = Self.corpusParts

        // Act
        let indices = parts.map(Self.indices(of:))
        let covered = indices.flatMap { $0 }

        // Assert
        #expect(covered.sorted() == Array(0..<Self.corpusSize))
        #expect(covered.count == Self.corpusSize)
        #expect(Self.shardParts.map(Self.indices(of:)).allSatisfy { shard in !shard.contains { $0.isMultiple(of: Self.corpusPeriod) } })
        #expect(Self.bodyParts.map(Self.indices(of:)).allSatisfy { body in body.count == 1 && body.allSatisfy { $0.isMultiple(of: Self.corpusPeriod) } })
        #expect(indices.map(\.count).max() ?? 0 <= 79)
        #expect(parts.count == 147)
    }

    /// Every ordinary input of the shard yields finite geometry, lines that tile the text without gaps or overlaps
    /// (only a rule's separator lies outside every line), regions inside the text, and a batch measurement equal to
    /// the prepared text's.
    @Test(arguments: FuzzTests.shardParts) func fuzzCorpusLaysOutWithConsistentGeometry(shard: LayoutCorpusPart) async throws {
        // Arrange
        let indices = Self.indices(of: shard)
        let requests = try Self.requests(of: shard)

        // Act
        let measured = await TextLayoutEngine.measure(requests)
        let findings = zip(zip(indices, requests), measured).flatMap { pair, measurement in
            let prepared = TextLayoutEngine.preparedText(for: pair.1)
            let batch = prepared.measurement == measurement ? [] : ["batch measurement differs from the prepared text's"]
            return (Self.violations(of: prepared) + batch).map { "input \(pair.0): \($0)" }
        }

        // Assert
        #expect(measured.count == indices.count)
        #expect(findings.isEmpty, "\(findings.count) violations, first: \(findings.prefix(5).joined(separator: "; "))")
    }

    /// Each 64 KiB body of the corpus, laid out once, yields the same geometry invariants. Its layout is the costliest
    /// of the corpus, so the case lays it out only as prepared text; the batch measurement of a text over a thousand
    /// lines long is held to its prepared text by `DeterminismTests`, on a long body with few spans, whose two
    /// layouts cost a fraction of one corpus body's.
    @Test(arguments: FuzzTests.bodyParts) func fuzzCorpusBodyLaysOutOnceWithConsistentGeometry(body: LayoutCorpusPart) throws {
        // Arrange
        let requests = try Self.requests(of: body)

        // Act
        let findings = requests.flatMap { Self.violations(of: TextLayoutEngine.preparedText(for: $0)) }

        // Assert
        #expect(requests.count == 1)
        #expect(findings.isEmpty, "\(findings.count) violations, first: \(findings.prefix(5).joined(separator: "; "))")
    }

    /// The most a numbered item's first line starts before the column: one list step at the largest text size.
    private static let listStepAllowance = 40.0

    /// Whether `line` is the first line of a list item, which begins with the tab before its marker.
    private static func startsListItem(_ line: PreparedLine, in prepared: PreparedText) -> Bool {
        prepared.text(in: line.range).hasPrefix("\t")
    }

    /// The broken invariants of one prepared text.
    private static func violations(of prepared: PreparedText) -> [String] {
        let length = prepared.attributedString.length
        let rects = prepared.interactiveRegions.flatMap(\.rects) + prepared.decorations.flatMap(\.rects)
        let lineEnds = zip(prepared.lines, prepared.lines.dropFirst())
        let units = Array(prepared.attributedString.string.utf16)
        let covered = prepared.lines.reduce(into: IndexSet()) { $0.insert(integersIn: $1.range.utf16Range) }
        let uncovered = IndexSet(integersIn: 0..<units.count).subtracting(covered)
        let checks: [(Bool, String)] = [
            (prepared.size.height.isFinite && prepared.size.height >= 0, "height \(prepared.size.height)"),
            (rects.allSatisfy { [$0.x, $0.y, $0.width, $0.height].allSatisfy(\.isFinite) && $0.width >= 0 && $0.height >= 0 }, "degenerate rectangle"),
            (prepared.lines.allSatisfy { !$0.range.isEmpty && $0.range.upperBound.utf16Offset <= length }, "empty or overlong line"),
            (lineEnds.allSatisfy { $0.range.upperBound <= $1.range.lowerBound }, "lines overlap or run backwards"),
            (lineEnds.allSatisfy { $0.bottom <= $1.top + 0.001 }, "lines overlap vertically"),
            // A numbered item's first line starts a list step early, where a wide number hangs into the gutter as Slack's does.
            (prepared.lines.allSatisfy { $0.origin.x >= (Self.startsListItem($0, in: prepared) ? -Self.listStepAllowance : 0) && $0.origin.x <= prepared.size.width },
             "line starts outside the column"),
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
