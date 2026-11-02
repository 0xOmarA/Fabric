import FabricCore
@testable import FabricNet
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing

/// `ResponseCollector`'s census meters (backbone 6.4, CR-W13-70): the body bytes it holds in memory
/// (`net.responseBody`) and the body file it has open (`files.open`) count while the body arrives and are back at zero
/// once the task finished, whether the body finished in memory, in its spill file or with an error. The transport takes
/// both meters from its census when it is built, so they show before any request.
@Suite(.scratchDirectory)
struct ResponseCollectorCensusTests {
    /// The collector's held bytes.
    private static let held = CensusName("net.responseBody")
    /// Open files.
    private static let files = CensusMeasure.live(CensusName("files.open"))

    /// A body below the threshold is held byte for byte while it arrives and released when it finishes in memory.
    @Test func memoryBodyIsHeldUntilItFinishes() throws {
        // Arrange
        let census = ResourceCensus.standalone()
        let collector = ResponseCollector(
            observer: RecordingObserver(), destination: .spill(try Self.plan(threshold: 4_096)), meters: CollectorMeters(in: census))
        collector.received(head: try CollectorWorkload.response(fields: [:]))
        Self.chunks(count: 3, size: 500).forEach { collector.received(data: $0) }
        let arriving = census.snapshot()[.heldBytes(Self.held)]

        // Act
        collector.finished(error: nil)

        // Assert
        #expect(arriving == 1_500)
        #expect(census.heldBytes(Self.held).reading == HeldReading(current: 0, peak: 1_500, imbalances: 0))
    }

    /// A body that passes the threshold moves to its spill file: one file is open, and the most ever held is the body
    /// up to the delivery that passed the threshold (four chunks of 300 bytes over a 1,024-byte threshold); the finished
    /// body closes the file and holds nothing.
    @Test func spilledBodyHoldsAtMostOneThresholdAndClosesItsFile() throws {
        // Arrange
        let census = ResourceCensus.standalone()
        let collector = ResponseCollector(
            observer: RecordingObserver(), destination: .spill(try Self.plan(threshold: 1_024)), meters: CollectorMeters(in: census))
        collector.received(head: try CollectorWorkload.response(fields: [:]))
        Self.chunks(count: 10, size: 300).forEach { collector.received(data: $0) }
        let spilling = census.snapshot()

        // Act
        collector.finished(error: nil)

        // Assert
        #expect(spilling[Self.files] == 1)
        #expect(spilling[.heldBytes(Self.held)] == 0)
        #expect(census.heldBytes(Self.held).reading == HeldReading(current: 0, peak: 1_200, imbalances: 0))
        #expect(census.snapshot()[Self.files] == 0)
    }

    /// A task that fails while its body spills closes and deletes the file: nothing stays open or held.
    @Test func failedSpillClosesItsFile() throws {
        // Arrange
        let census = ResourceCensus.standalone()
        let collector = ResponseCollector(
            observer: RecordingObserver(), destination: .spill(try Self.plan(threshold: 1_024)), meters: CollectorMeters(in: census))
        collector.received(head: try CollectorWorkload.response(fields: ["Content-Length": "4096"]))
        collector.received(data: Self.chunks(count: 1, size: 512)[0])
        let open = census.snapshot()[Self.files]

        // Act
        collector.finished(error: URLError(.networkConnectionLost))

        // Assert
        #expect(open == 1)
        #expect(census.snapshot()[Self.files] == 0)
        #expect(census.snapshot()[.heldBytes(Self.held)] == 0)
        #expect(census.snapshot()[.liveImbalances(CensusName("files.open"))] == 0)
    }

    /// A transport just built, before any request, lists both of its collectors' meters at zero in the census it was
    /// given: a composition root's census shows them before the runtime runs.
    @Test func newTransportRegistersItsCollectorMetersAtZero() {
        // Arrange
        let census = ResourceCensus.standalone()

        // Act
        let transport = URLSessionTransport(appVersion: "census", census: census)
        let snapshot = census.snapshot()

        // Assert
        #expect(snapshot.counts[.heldBytes(Self.held)] == 0)
        #expect(snapshot.counts[Self.files] == 0)
        withExtendedLifetime(transport) {}
    }

    /// A spill plan in a fresh scratch folder.
    private static func plan(threshold: Int) throws -> SpillPlan {
        let folder = try TestScratch.newFolder(named: "spill")
        return SpillPlan(threshold: threshold, partial: folder.appending(path: "sync.json.partial"), complete: folder.appending(path: "sync.json"))
    }

    /// `count` chunks of `size` bytes.
    private static func chunks(count: Int, size: Int) -> [Data] {
        (0..<count).map { Data(repeating: UInt8(truncatingIfNeeded: $0 + 1), count: size) }
    }
}
