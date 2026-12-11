import Foundation

import Testing

@testable import FabricTextLayout

/// Measurement is a pure function of the request, whichever thread runs it (ES 1.7.8: measured in parallel, cached
/// by key, so a height computed on one thread must equal the height computed on any other).
///
/// Weaker oracle: Core Text is the platform's only typesetter and none of the third-party counterparts lays out
/// text, so the reference is a serial run of the same engine on one task; what the test can catch is any
/// dependence on thread, scheduling or shared mutable state (a font cache shared across tasks, an order-dependent
/// merge of the parallel chunks).
struct DeterminismTests {
    /// Eight concurrent parallel batches over the varied corpus, each fanned out across the global executor's
    /// threads, equal the serial measurements bit for bit, and `prepare` agrees with both.
    @Test func measurementIsDeterministicAcrossThreads() async throws {
        // Arrange
        let requests = try LayoutFixtures.variedRequests()
        let serial = requests.map { TextLayoutEngine.measurement(of: $0) }

        // Act
        let parallel = await withTaskGroup(of: [TextMeasurement].self) { group in
            for _ in 0..<8 {
                group.addTask { await TextLayoutEngine.measure(requests) }
            }
            return await group.reduce(into: [[TextMeasurement]]()) { $0.append($1) }
        }
        let prepared = await TextLayoutEngine.prepare(requests).map(\.measurement)

        // Assert
        #expect(parallel.count == 8)
        #expect(parallel.allSatisfy { $0 == serial })
        #expect(prepared == serial)
        #expect(Set(serial.map(\.height)).count > LayoutFixtures.varied.count)
        #expect(serial.allSatisfy { $0.height > 0 && $0.lineCount > 0 })
    }

    @Test(arguments: LayoutFixtures.varied)
    func reflowPreservesFreshLayout(html: String) throws {
        var source: TextLayoutEngine.ReflowSource?
        for width in [600, 320, 120, 40, 320] {
            let request = try LayoutFixtures.request(html: html, width: width)
            let reflowed = TextLayoutEngine.preparedText(for: request, reusing: &source)
            let fresh = TextLayoutEngine.preparedText(for: request)

            #expect(reflowed.size == fresh.size)
            #expect(reflowed.measurement == fresh.measurement)
            #expect(reflowed.decorations == fresh.decorations)
            #expect(reflowed.maths == fresh.maths)
            #expect(reflowed.attributedString.string == fresh.attributedString.string)
            #expect(reflowed.lines.map(\.range) == fresh.lines.map(\.range))
            #expect(reflowed.lines.map(\.origin) == fresh.lines.map(\.origin))
            #expect(reflowed.lines.map(\.metrics) == fresh.lines.map(\.metrics))
            #expect(reflowed.lines.map(\.padding) == fresh.lines.map(\.padding))
            #expect(reflowed.lineInks.count == fresh.lineInks.count)
            for (actual, expected) in zip(reflowed.lineInks, fresh.lineInks) {
                #expect(actual.map(\.start) == expected.map(\.start))
                #expect(actual.map(\.end) == expected.map(\.end))
                #expect(actual.map(\.colour) == expected.map(\.colour))
                #expect(actual.map(\.role) == expected.map(\.role))
            }
        }
    }

    /// A body over a thousand lines long measures in a batch exactly as its prepared text does: the property the
    /// layout corpus's 64 KiB bodies leave to this test, so each of them is laid out once. Few spans keep its two
    /// layouts a fraction of a corpus body's work, which grows with the pieces of line its thousand spans cover.
    @Test func batchMeasurementOfABodyOverAThousandLinesEqualsItsPreparedText() async throws {
        // Arrange
        let words = String(repeating: "word ", count: 60)
        let paragraphs = (0..<200).map { paragraph in
            paragraph.isMultiple(of: 20)
                ? "<p>\(words)<a href=\"https://x.org/\(paragraph)\">link</a> <span data-mx-spoiler>hidden</span> <code>code</code></p>"
                : "<p>\(words)</p>"
        }
        let request = try LayoutFixtures.request(html: paragraphs.joined(), width: 320)

        // Act
        let batch = await TextLayoutEngine.measure([request])
        let prepared = TextLayoutEngine.preparedText(for: request)

        // Assert
        #expect(batch == [prepared.measurement])
        #expect(prepared.lines.count > 1_000)
        #expect(prepared.interactiveRegions.count == 20)
    }

    /// A batch larger than the processor count is split into chunks and reassembled in request order: the i-th
    /// measurement belongs to the i-th request.
    @Test func parallelBatchKeepsRequestOrder() async throws {
        // Arrange
        let requests = try (1...64).map { count in try LayoutFixtures.request(plain: String(repeating: "word ", count: count * 10), width: 200) }
        let expected = requests.map { TextLayoutEngine.measurement(of: $0).lineCount }

        // Act
        let measured = await TextLayoutEngine.measure(requests).map(\.lineCount)

        // Assert
        #expect(measured == expected)
        #expect(measured == measured.sorted())
        #expect(measured.first ?? 0 < measured.last ?? 0)
    }

    /// An empty batch measures and prepares to nothing.
    @Test func emptyBatchYieldsNoResults() async {
        // Arrange
        let requests = [LayoutRequest]()

        // Act
        let measured = await TextLayoutEngine.measure(requests)
        let prepared = await TextLayoutEngine.prepare(requests)

        // Assert
        #expect(measured.isEmpty)
        #expect(prepared.isEmpty)
    }
}
