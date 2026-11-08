import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing

@testable import FabricTestHarness

/// Tests of the pending-wait registry (run-17 package E-WATCHDOG, docs/TESTING.md section 2, Waiting): a wait is held
/// against the test whose task began it for exactly as long as its body runs, and the journal the runner's
/// no-progress watchdog reads after a kill gets one line when it begins and one when it ends. Every outcome follows
/// from the order of the test's own calls.
@Suite(.scratchDirectory) struct PendingWaitsTests {
    /// A wait is pending, numbered and stamped with the running test while its body runs, and gone once the body
    /// returned.
    @Test func waitIsPendingAgainstItsTestWhileItsBodyRunsAndEndsWithIt() async throws {
        // Arrange
        let registry = PendingWaitRegistry(journal: .memoryOnly, process: 7)
        let own = RunningTest.test(id: String(describing: try #require(Test.current).id))

        // Act
        let during = await registry.awaiting("peer to answer sync_once") { registry.pending }
        let after = registry.pending

        // Assert
        #expect(during == [PendingWait(number: 1, test: own, awaits: "peer to answer sync_once")])
        #expect(after.isEmpty)
    }

    /// The journal keeps what another process wrote before, and gets one begin line while the body runs and one end
    /// line after it, also for a body that throws.
    @Test func journalGetsABeginAndAnEndLinePerWaitEvenWhenTheBodyThrows() async throws {
        // Arrange
        let journal = try TestScratch.newFolder(named: "journal").appending(path: "waits.jsonl")
        try #"{"wait":1,"process":40,"test":null,"awaits":"earlier"}"#.appending("\n").write(to: journal, atomically: true, encoding: .utf8)
        let registry = PendingWaitRegistry(journal: .file(journal), process: 4711)
        let id = String(describing: try #require(Test.current).id)

        // Act
        let during = await registry.awaiting("tuwunel to exit") { (try? String(contentsOf: journal, encoding: .utf8)) ?? "" }
        await #expect(throws: HarnessFailure.self) {
            try await registry.awaiting("nio-alice to answer sync_once") { () async throws(HarnessFailure) in
                throw .cancelled(what: "nio-alice to answer sync_once")
            }
        }
        let after = try String(contentsOf: journal, encoding: .utf8)

        // Assert
        let earlier = #"{"wait":1,"process":40,"test":null,"awaits":"earlier"}"# + "\n"
        let first = #"{"wait":1,"process":4711,"test":"\#(id)","awaits":"tuwunel to exit"}"# + "\n"
        #expect(during == earlier + first)
        #expect(after == earlier + first + #"{"done":1,"process":4711}"# + "\n"
            + #"{"wait":2,"process":4711,"test":"\#(id)","awaits":"nio-alice to answer sync_once"}"# + "\n"
            + #"{"done":2,"process":4711}"# + "\n")
    }

    /// Two registries that share one journal, as the test processes of one runner call do, each with a descriptor
    /// of its own, interleave their lines without either overwriting the other's: every write lands at the end of
    /// what the file holds then, not where its own descriptor last wrote.
    @Test func registriesSharingOneJournalKeepEachOthersLinesInTheOrderTheyWereWritten() async throws {
        // Arrange
        let journal = try TestScratch.newFolder(named: "journal").appending(path: "waits.jsonl")
        let first = PendingWaitRegistry(journal: .file(journal), process: 40)
        let second = PendingWaitRegistry(journal: .file(journal), process: 41)
        let id = String(describing: try #require(Test.current).id)

        // Act
        await first.awaiting("tuwunel to exit") {
            await second.awaiting("nio-alice to answer sync_once") {}
            await second.awaiting("nio-bob to answer sync_once") {}
        }
        let written = try String(contentsOf: journal, encoding: .utf8)

        // Assert
        #expect(written == #"{"wait":1,"process":40,"test":"\#(id)","awaits":"tuwunel to exit"}"# + "\n"
            + #"{"wait":1,"process":41,"test":"\#(id)","awaits":"nio-alice to answer sync_once"}"# + "\n"
            + #"{"done":1,"process":41}"# + "\n"
            + #"{"wait":2,"process":41,"test":"\#(id)","awaits":"nio-bob to answer sync_once"}"# + "\n"
            + #"{"done":2,"process":41}"# + "\n"
            + #"{"done":1,"process":40}"# + "\n")
    }

    /// A wait begun on a task outside any scoped test is stamped as such, and a sighting that was waiting for it
    /// returns it once it begins.
    @Test func sightingReturnsAWaitThatBeginsLaterOnATaskOutsideAnyTest() async {
        // Arrange
        let registry = PendingWaitRegistry(journal: .memoryOnly, process: 7)
        let sighting = Task { await registry.sighting { $0.awaits == "harness template build" } }
        let (released, release) = AsyncStream<Void>.makeStream()

        // Act
        let detached = Task.detached {
            await registry.awaiting("harness template build") { for await _ in released {} }
        }
        let seen = await sighting.value
        release.finish()
        await detached.value

        // Assert
        #expect(seen == PendingWait(number: 1, test: .outsideAnyTest, awaits: "harness template build"))
        #expect(registry.pending.isEmpty)
    }
}
