import FabricCore
import FabricSearch
import FabricStore
import FabricTestScratchTesting
import FabricTestSearchQuality
import Foundation
import Testing

/// The batch path's figures (a reporting suite, docs/TESTING.md rule 4: `SEARCH-WRITER` lines on standard output,
/// never a failure on a number): the generated corpus placed as history in the store in transactions of 1,000, the
/// drain following with a backlog of at most 10,000 rows as the history fetch's back-pressure keeps it; counted work per
/// thousand messages on the store's writer (statement steps of `SearchFileStage`), on the reader (statement steps of the
/// plan) and analyses; and the clock of the drain alone.
@Suite(.serialized, .scratchDirectory, .reportRun)
struct SearchFileBatchReportTests {
    /// 100,000 and 1,000,000 messages.
    @Test(arguments: [CorpusSize.medium, CorpusSize.large])
    func batchPath(size: CorpusSize) async throws {
        // Arrange
        let generated = ContinuousClock().now
        let corpus = try CorpusGenerator.make(size: size)
        let generation = ContinuousClock().now - generated
        let messages = corpus.messages
        let harness = try await SearchFileHarness.make(receiveLimit: ServerInstant(milliseconds: 1_900_000_000_000))
        var writerSteps: Int64 = 0
        var drainClock = Duration.zero
        var storeClock = Duration.zero
        let clock = ContinuousClock()
        var stored = 0

        // Act
        while stored < messages.count {
            let end = min(stored + 10_000, messages.count)
            var start = stored
            let storing = clock.now
            while start < end {
                let events = (start..<min(start + 1_000, end)).map { index in
                    let message = messages[index]
                    let event = TestEvent(
                        id: TestIDs.event("m\(index)"), type: "m.room.message",
                        sender: TestIDs.user("@person\(message.sender.index):fabric.test"), timestamp: message.time,
                        content: CorpusEvents.content(body: message.text, files: message.attachments.map(\.name), threadRoot: nil))
                    return (event, TestIDs.room("c\(message.conversation.index)"))
                }
                writerSteps += try await harness.storeCountingStage(events)
                start += 1_000
            }
            storeClock += clock.now - storing
            let began = clock.now
            try await harness.drain()
            drainClock += clock.now - began
            stored = end
        }

        // Assert
        let work = harness.live.counters.work
        let counts = harness.live.counters.counts
        let count = Double(messages.count)
        let perThousand = { (value: Int64) in Double(value) * 1_000 / count }
        let seconds = { (duration: Duration) in Double(duration.components.seconds) + Double(duration.components.attoseconds) / 1e18 }
        print(
            "SEARCH-WRITER messages=\(messages.count) written=\(counts.written) unchanged=\(counts.unchanged) chunks=\(work.chunks) "
                + "writer-stage-steps-per-1000=\(perThousand(writerSteps)) reader-steps-per-1000=\(perThousand(work.readerSteps)) "
                + "analyses-per-1000=\(perThousand(work.analysed)) drain-seconds=\(seconds(drainClock)) "
                + "drain-messages-per-second=\(count / max(seconds(drainClock), 0.001)) store-seconds=\(seconds(storeClock)) "
                + "corpus-seconds=\(seconds(generation))")
        #expect(counts.written > 0)
        await harness.close()
    }
}
