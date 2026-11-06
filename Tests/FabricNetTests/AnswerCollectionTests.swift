import FabricAPI
import FabricCore
import FabricJSON
@testable import FabricNet
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing

/// `AnswerCollection` (backbone 2.1, 6.4; CR-W13-133): an answer a transport received whole reaches the observer as
/// URL loading's collection reports it, its body in deliveries of at most 64 KiB, spilled to the plan's file once it
/// passes the threshold, with the census meters of the transport's census moving as a `ResponseCollector`'s do.
@Suite(.scratchDirectory)
struct AnswerCollectionTests {
    /// The collection's held bytes.
    private static let held = CensusName("net.responseBody")

    /// A 200 KiB answer under a 100 KiB spill threshold finishes in the spill file with every byte, and the most body
    /// bytes ever held in memory are those up to the delivery that passed the threshold (two deliveries of 64 KiB);
    /// once it finished nothing is held and no file is open.
    @Test func answerAboveTheThresholdSpillsInDeliveriesOfAtMost64KiB() throws {
        // Arrange
        let census = ResourceCensus.standalone()
        let collection = AnswerCollection(census: census)
        let observer = RecordingObserver()
        let folder = AccountFolder(["staging", "spill"], in: try TestScratch.newFolder(named: "account"))
        let plan = SpillPlan(threshold: 102_400, folder: folder, name: .sync)
        let body = (0..<204_800).map { UInt8(truncatingIfNeeded: $0) }
        let url = try #require(URL(string: "https://example.org/_matrix/client/v3/sync"))

        // Act
        collection.report(status: 200, headers: ResponseHeaders(fields: []), body: body, url: url, destination: .spill(plan), to: observer)

        // Assert
        guard case .response(let response)? = observer.completion, case .source(_) = response.body else {
            Issue.record("the answer did not finish in its spill file: \(String(describing: observer.completion))")
            return
        }
        #expect(response.status == 200)
        #expect(try Data(contentsOf: plan.complete) == Data(body))
        #expect(observer.receivedBytes == body.count)
        #expect(census.heldBytes(Self.held).reading == HeldReading(current: 0, peak: 2 * AnswerCollection.deliveryBytes, imbalances: 0))
        #expect(census.snapshot()[.live(CensusName("files.open"))] == 0)
    }

    /// An answer below the threshold finishes in memory with its bytes and its headers.
    @Test func answerBelowTheThresholdFinishesInMemoryWithItsHeaders() throws {
        // Arrange
        let census = ResourceCensus.standalone()
        let observer = RecordingObserver()
        let folder = AccountFolder(["staging", "spill"], in: try TestScratch.newFolder(named: "account"))
        let headers = ResponseHeaders(fields: [ResponseHeaders.Field(name: "Retry-After", value: "3")])
        let url = try #require(URL(string: "https://example.org/_matrix/client/v3/sync"))

        // Act
        AnswerCollection(census: census).report(
            status: 429, headers: headers, body: Array("{}".utf8), url: url, destination: .spill(SpillPlan(threshold: 1_024, folder: folder, name: .sync)),
            to: observer)

        // Assert
        guard case .response(let response)? = observer.completion, case .memory(let bytes) = response.body else {
            Issue.record("the answer did not finish in memory: \(String(describing: observer.completion))")
            return
        }
        #expect(response.status == 429)
        #expect(response.headers.value(of: "Retry-After") == "3")
        #expect(bytes == Array("{}".utf8))
        #expect(census.heldBytes(Self.held).reading.current == 0)
    }
}
