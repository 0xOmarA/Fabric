import FabricAPI
import FabricCore
import FabricCrypto
import FabricE2EE
import FabricStore
import FabricTestHarness
import FabricTestScratchTesting
import Foundation
import Testing

/// Device-list tracking against tuwunel (EI 1.14, C75).
@Suite(.scratchDirectory)
struct DeviceTrackingIntegrationTests {
    /// A tracked user on a server tuwunel cannot reach is reported in `failures`: the user becomes `failing`
    /// after one `/keys/query`, five idle sync batches query nobody, and a change reported for the user
    /// costs exactly one more query, after which the user is failing for the second time. Queries are counted
    /// from after the first sync, whose own-list query is not about the remote user. Level L1 (tuwunel,
    /// federation disabled, so every remote server fails).
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(3)))
    func failingRemoteUserQueriedBoundedTimesWhenIdle() async throws {
        try await E2EEScenario.with { scenario in
            // Arrange
            try await scenario.device.settle()
            try await scenario.device.sync()
            try await scenario.device.settle()
            let baseline = scenario.sender.requests(.queryKeys).count
            let remote = try UserId("@bob:unreachable.invalid")
            let tracker = DeviceTracker(creator: scenario.device.creator)
            try await scenario.device.store.write { txn throws(StoreFailure) in try tracker.track([remote], in: &txn) }
            try await scenario.device.settle()
            let afterFirstQuery = scenario.sender.requests(.queryKeys).count - baseline

            // Act
            for _ in 0..<5 {
                try await scenario.device.sync()
                try await scenario.device.settle()
            }
            let afterIdle = scenario.sender.requests(.queryKeys).count - baseline
            try await scenario.device.store.write { txn throws(StoreFailure) in try tracker.markDirty([remote], in: &txn) }
            try await scenario.device.settle()

            // Assert
            #expect(afterFirstQuery == 1)
            #expect(afterIdle == 1)
            #expect(scenario.sender.requests(.queryKeys).count - baseline == 2)
            let state = try await scenario.device.store.read { txn throws(StoreFailure) in
                guard case .interned(let nid) = try txn.lookup(remote) else { return TrackedUserLookup.confirmedAbsent }
                return try TrackedUserStore.user(nid, in: txn)
            }
            guard case .found(let record) = state else {
                Issue.record("the remote user is not tracked")
                return
            }
            #expect(record.listState == .failing(consecutiveFailures: 2))
            #expect(record.tracking == .tracked)
        }
    }

    /// PN-S49's device tracking: an account that shares no encrypted room still learns of its own new device.
    /// A second device of alice logs in and nio uploads its keys; Fabric's next incremental batch names alice
    /// in `device_lists.changed`, the query loop asks for her list, and the new device is stored with the
    /// identity keys nio published. Level L1 (tuwunel, nio).
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(3)))
    func ownNewDeviceIsQueriedWithoutAnyEncryptedRoom() async throws {
        try await E2EEScenario.with { scenario in
            // Arrange
            try await scenario.device.settle()
            try await scenario.device.sync()
            try await scenario.device.settle()
            let second = try await scenario.secondDevice()
            let nio = try await scenario.nio(second)
            let published: Ed25519PublicKey
            do {
                try await nio.syncOnce()
                published = try await scenario.publishedSigningKey(of: second)
                await nio.stop()
            } catch {
                await nio.stop()
                throw error
            }

            // Act
            try await scenario.device.sync()
            try await scenario.device.settle()

            // Assert
            let alice = scenario.alice.userID
            let stored = try await scenario.device.store.read { txn throws(StoreFailure) -> [StoredDevice] in
                guard case .interned(let nid) = try txn.lookup(alice) else { return [] }
                return try DeviceStore.devices(of: nid, in: txn)
            }
            let device = try #require(stored.first { $0.id == second.deviceID })
            #expect(device.ed25519 == published)
            #expect(Set(stored.map(\.id)) == [scenario.alice.deviceID, second.deviceID])
        }
    }
}
