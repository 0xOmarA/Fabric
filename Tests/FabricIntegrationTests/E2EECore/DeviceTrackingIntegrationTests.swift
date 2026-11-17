import FabricAPI
import FabricCore
import FabricCrypto
import FabricE2EE
import FabricStore
import FabricTestHarness
import FabricTestScratchTesting
import FabricTestTime
import Foundation
import Testing

/// Device-list tracking against tuwunel (EI 1.14, C75).
@Suite(.scratchDirectory)
struct DeviceTrackingIntegrationTests {
    /// A tracked user on a server tuwunel cannot reach is reported in `failures`: the user becomes `failing` after one
    /// `/keys/query`. Idle sync batches query nobody, but the owner's retry timer does (the audit's A-2; it once stayed
    /// failing for good): at once when its lease starts, then after a pause that doubles with each failure, 2 minutes after
    /// the second and not a millisecond sooner, then 4. The test makes the timer look itself at each instant it forces
    /// on the manual clock (`FailingListRetries.look`), so nothing waits on the timer's own loop. Queries are counted from after the first sync, whose own-list query
    /// is not about the remote user. Level L1 (tuwunel, federation disabled, so every remote server fails).
    @Test
    func failingRemoteUserIsAskedAgainOnAGrowingPause() async throws {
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
            let store = scenario.device.store
            let retries = FailingListRetries(
                creator: scenario.device.creator, writer: store.writer, readers: store.readers, feed: store.feed, time: store.time)
            let queries = { scenario.sender.requests(.queryKeys).count - baseline }
            let look = {
                _ = try await retries.look()
                try await scenario.device.settle()
            }

            // Act
            try await look()
            let atLeaseStart = queries()
            for _ in 0..<5 {
                try await scenario.device.sync()
                try await scenario.device.settle()
            }
            try await look()
            let afterIdle = queries()
            await scenario.clocks.advance(by: .seconds(120) - .milliseconds(1))
            try await look()
            let justBefore = queries()
            await scenario.clocks.advance(by: .milliseconds(1))
            try await look()
            let atTwoMinutes = queries()
            try await look()
            await scenario.clocks.advance(by: .seconds(240))
            try await look()
            let atFourMore = queries()

            // Assert
            #expect(afterFirstQuery == 1)
            #expect(atLeaseStart == 2)
            #expect(afterIdle == 2)
            #expect(justBefore == 2)
            #expect(atTwoMinutes == 3)
            #expect(atFourMore == 4)
            let state = try await scenario.device.store.read { txn throws(StoreFailure) in
                guard case .interned(let nid) = try txn.lookup(remote) else { return TrackedUserLookup.confirmedAbsent }
                return try TrackedUserStore.user(nid, in: txn)
            }
            guard case .found(let record) = state else {
                Issue.record("the remote user is not tracked")
                return
            }
            #expect(record.listState == .failing(consecutiveFailures: 4))
            #expect(record.tracking == .tracked)
        }
    }

    /// PN-S49's device tracking: an account that shares no encrypted room still learns of its own new device.
    /// A second device of alice logs in and nio uploads its keys; Fabric's next incremental batch names alice
    /// in `device_lists.changed`, the query loop asks for her list, and the new device is stored with the
    /// identity keys nio published. Level L1 (tuwunel, nio).
    @Test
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

