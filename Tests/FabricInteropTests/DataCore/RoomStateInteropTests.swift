import Testing

import FabricCore
import FabricJSON
import FabricProtocol
import FabricStore
import FabricSync
import FabricTestHarness
import FabricTestScratchTesting

/// Differential tests of the room state model against tuwunel (DC 20.2 "Sync engine, state model",
/// third-party oracle).
@Suite(.scratchDirectory) struct RoomStateInteropTests {
    /// After an initial sync, an incremental `state_after` sync and an incremental legacy sync, Fabric's state
    /// map holds exactly tuwunel's state keys with tuwunel's event IDs; the topic Bob set to invalid content
    /// keeps its key and reads as absent (DC 6.6, D3, backbone 8.2; C47, C49, C85).
    ///
    /// Bob (nio) creates the room and invites Alice; Alice joins and syncs with raw HTTP. Between syncs Bob
    /// replaces keys, adds keys and sends messages, so the incremental responses carry deltas, and the legacy
    /// response carries state events in its timeline that must be replayed. The oracle is
    /// `GET /rooms/{roomId}/state` as Alice after the last sync.
    @Test func stateMapMatchesTuwunelAfterSnapshotStateAfterAndLegacySyncs() async throws {
        try await TuwunelInstance.withInstance(InstanceVariant(suite: "room-state")) { instance in
            // Arrange
            let alice = try await instance.registerUser(prefix: "alice")
            let bob = try await instance.registerUser(prefix: "bob")
            let nio = try await NioPeer.start(account: bob, homeserver: instance.baseURL)
            try await nio.syncOnce()
            let room = try await nio.createRoom(name: "Interop state", invite: [alice.userID])
            let scenario = RoomStateScenario(instance: instance, alice: alice, bob: bob, room: room)
            try await scenario.joinAsAlice()
            try await scenario.putState("m.room.topic", content: ["topic": "First"])
            try await scenario.putState("org.fabric.custom", stateKey: "k", content: ["v": 1])
            let store = try await InteropAccountStore.make()
            let ingest = RoomStateIngest(account: alice.userID)
            let facts = RoomFacts(account: alice.userID)

            // Act
            let initial = try await scenario.sync(since: nil, stateAfter: .requested)
            _ = try await store.write { txn throws(StoreFailure) in try ingest.apply(initial.delta, from: .stream(.skeleton(.initialLogin)), in: &txn) }
            try await scenario.putState("m.room.topic", content: ["topic": "Second"])
            try await scenario.putState("org.fabric.custom", stateKey: "k", content: ["v": 2])
            try await scenario.putState("org.fabric.added", stateKey: "", content: ["v": 1])
            _ = try await nio.sendText("between", to: room)
            let afterSync = try await scenario.sync(since: initial.nextBatch, stateAfter: .requested)
            _ = try await store.write { txn throws(StoreFailure) in
                try ingest.apply(afterSync.delta, from: .stream(.incremental(.unobserved)), in: &txn)
            }
            try await scenario.putState("m.room.name", content: ["name": "Renamed"])
            try await scenario.putState("org.fabric.custom", stateKey: "k", content: ["v": 3])
            _ = try await nio.sendText("again", to: room)
            let invalidTopic = try await scenario.putState("m.room.topic", content: ["topic": 42])
            let legacy = try await scenario.sync(since: afterSync.nextBatch, stateAfter: .legacy)
            _ = try await store.write { txn throws(StoreFailure) in try ingest.apply(legacy.delta, from: .stream(.incremental(.unobserved)), in: &txn) }
            let stored = try await store.stateRows(room)
            let server = try await scenario.serverState()
            let topic = try await store.readers.read { txn throws(StoreFailure) in try facts.state("m.room.topic", of: room, in: txn) }.value
            await nio.stop()

            // Assert
            #expect(initial.usedStateAfter)
            #expect(afterSync.usedStateAfter)
            #expect(!legacy.usedStateAfter)
            #expect(server.count >= 9)
            #expect(stored.keys == server)
            #expect(stored.invalid == ["m.room.topic| -> \(invalidTopic.rawValue)"])
            guard case .absent(.confirmed) = topic else {
                Issue.record("expected the invalid topic to read as confirmed absent, got \(topic)")
                return
            }
        }
    }
}
