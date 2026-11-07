import FabricCore
@testable import FabricHostKit
import FabricJSON
import FabricRuntime
import FabricStore
import FabricSync
import FabricTestScratch
import FabricTestScratchTesting
import FabricTestTime
import Testing

/// The arrival journal's switch at acquisition (agent access 8.2): an account whose grant row the registry already holds
/// when an episode's owner acquires it records from that owner's first `/sync`, with no `agentAccessChanged` after the
/// acquisition. `OwnershipCoordinator` reads the environment's grant presence (`RegistryGrantPresence` in the host, as
/// in the app and the agent) before the account runtime starts.
@Suite(.scratchDirectory)
struct ArrivalJournalAcquisitionTests {
    /// The client approves on Alice's account in the first episode, whose `agentAccessChanged` the next episode's runtime
    /// never hears (it subscribes to signals only when it runs); the next episode acquires the account and its first
    /// `/sync` delivers one account-data document, which the journal records.
    @Test func accountGrantedBeforeItsOwnerAcquiresItRecordsTheFirstSyncsArrivals() async throws {
        // Arrange
        let world = try await CompositionWorld.start(named: "journal-acquired")
        let serving = try await world.serve()
        _ = try await world.approvedConnection(on: serving, scope: "read")
        await world.stopServing(serving)
        await world.runtime.quit(.terminating)
        await world.running.value
        await world.access.episodeEnded()
        let firstSync: JSONValue = ["next_batch": "s2", "account_data": ["events": [["type": "org.fabric.test.arrival", "content": ["n": 1]]]]]

        // Act
        let episode = try await world.nextEpisode(firstSync: firstSync)
        guard case .readers(let readers) = await world.access.readers(for: world.account) else {
            Issue.record("the account's store could not be read")
            return
        }
        let rows = try await readers.read { snapshot throws(StoreFailure) in
            try ArrivalJournalRead.rows(after: 0, upTo: Int64.max, limit: Int64.max, in: snapshot)
        }.value
        await episode.runtime.quit(.terminating)
        await episode.running.value
        await world.host.settleAfterQuit()

        // Assert
        #expect(rows.map { JournalEntry(source: $0.source, type: $0.type) } == [JournalEntry(source: .accountData, type: "org.fabric.test.arrival")])
    }
}

/// One journal row's source and type.
private struct JournalEntry: Equatable {
    /// The source.
    let source: ArrivalSource?
    /// The type.
    let type: String
}
