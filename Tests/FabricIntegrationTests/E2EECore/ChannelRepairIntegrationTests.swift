import FabricCore
import FabricCrypto
import FabricE2EE
import FabricJSON
import FabricStore
import FabricTestHarness
import FabricTestScratchTesting
import Foundation
import Testing

/// Olm channel repair against nio (C37; EI 1.15, 4.2 "Olm": nio to-device): nio is the peer whose messages
/// Fabric cannot decrypt and the receiver of Fabric's `m.dummy`.
@Suite(.scratchDirectory)
struct ChannelRepairIntegrationTests {
    /// Fabric loses its Olm session with nio's device after receiving nio's first room key. nio's next room
    /// key arrives on the session Fabric no longer has, and is undecryptable: Fabric starts one repair, claims
    /// one of nio's one-time keys, creates a new session, sends `m.dummy` over it, which nio decrypts, and
    /// resets its share of an active outbound session to nio's device to `pending` with its original first
    /// index, so the key is shared again. The repair is stamped with the sync response's homeserver time.
    /// Level L1 (tuwunel, nio).
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(3)))
    func deletedOlmSessionTriggersDummyAndReshare() async throws {
        try await E2EEScenario.with { scenario in
            // Arrange
            try await scenario.device.settle()
            let bob = try await scenario.register("bob")
            let nio = try await scenario.nio(bob)
            let room = try await nio.createRoom(name: "repair", encryption: .encrypted, invite: [scenario.alice.userID])
            try await scenario.joinAsAlice(room)
            try await nio.syncOnce()
            try await nio.sendText("before the loss", to: room)
            let first = try await scenario.device.sync()
            try await scenario.device.settle()
            let bobDevice = try await scenario.device.store.read { txn throws(StoreFailure) in
                guard case .interned(let nid) = try txn.lookup(bob.userID) else { return [StoredDevice]() }
                return try DeviceStore.devices(of: nid, in: txn)
            }
            try await ShareInspection.recordSentShare(room: room, to: bob.userID, device: bob.deviceID, fromIndex: 5, in: scenario.device.store)
            try await ShareInspection.deleteOlmSessions(in: scenario.device.store)
            _ = try await nio.peer.send("ext_ei_rotate", ["room": .string(room.rawValue)])
            try await nio.sendText("after the loss", to: room)

            // Act
            let second = try await scenario.device.sync()
            try await scenario.device.settle()
            try await nio.syncOnce()
            let dummy = try await nio.peer.waitForEvent(named: "to_device") { data in
                (try? data.decode(String.self, at: "type")) == "DummyEvent"
            }

            // Assert
            await nio.stop()
            #expect(first.summary.decrypted == 1)
            #expect(second.summary.undecryptable == 1)
            #expect(second.summary.decrypted == 0)
            #expect(try dummy.data.decode(String.self, at: "sender") == scenario.alice.userID.rawValue)
            #expect(bobDevice.map(\.id) == [bob.deviceID])
            let curve = try #require(bobDevice.first?.curve25519)
            #expect(try await ShareInspection.sessions(with: curve, in: scenario.device.store) == [.outbound])
            #expect(try await ShareInspection.shares(to: bob.userID, device: bob.deviceID, in: scenario.device.store) == [ShareRow(state: 1, fromIndex: 5)])
            let repair = try await scenario.device.store.read { txn throws(StoreFailure) in try ChannelRepair.lastRepair(of: curve, in: txn) }
            guard case .known(let stamped) = second.serverTime else {
                Issue.record("the sync response carried no Date")
                return
            }
            #expect(repair == .found(RepairRecord(lastRepairAt: stamped, inFlight: .idle)))
        }
    }
}
