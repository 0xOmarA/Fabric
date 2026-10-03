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
