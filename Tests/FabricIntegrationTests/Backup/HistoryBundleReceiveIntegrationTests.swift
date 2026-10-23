import FabricAPI
import FabricCore
import FabricE2EE
import FabricJSON
import FabricProtocol
import FabricStore
import FabricTestHarness
import FabricTestScratchTesting
import Foundation
import Testing

/// The receive side of history sharing against tuwunel and nio (EI 1.30; spec "Receiving a key bundle event"): when a
/// bundle is imported, and that none of its sessions is lost to a device list not queried yet.
@Suite(.scratchDirectory)
struct HistoryBundleReceiveIntegrationTests {
    /// Bob's Fabric device receives alice's bundle of three shareable sessions without knowing alice's devices (it has
    /// never queried her list), and the join from her invite is reported. The first import stores none of her sessions,
    /// since none can be attributed, and keeps the bundle `importing` instead of marking it imported; it starts
    /// following alice, whose list the engine then queries; the next drain imports all three sessions with provenance
    /// `historyBundle(alice)` and marks the bundle imported. Level L1 (tuwunel to-device, media and `/keys/query`).
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(4)))
    func bundleImportWaitsForTheInvitersDeviceList() async throws {
        try await HistoryScenario.with { scenario in
            // Arrange
            let parties = try await BundleParties.prepare(in: scenario)
            let room = try RoomId("!waits:example.org")
            let shared = try await SessionSeeds.plant(3, in: room, on: parties.sender, shared: .shared)
            try await parties.share(room)
            let now = try parties.receiverNow()
            try await parties.receiver.store.write { txn throws(StoreFailure) in
                _ = try HistoryBundles.joined(room, invitedBy: parties.alice.userID, at: now, in: &txn)
            }

            // Act
            try await parties.receiver.drainJobs()
            let stateWhileWaiting = try await BundleRows.state(room: room, inviter: parties.alice.userID, on: parties.receiver)
            let storedWhileWaiting = try await DeviceRows.provenances(of: shared, on: parties.receiver)
            let aliceWhileWaiting = try await DeviceRows.keys(of: parties.alice.userID, device: parties.alice.deviceID, on: parties.receiver)
            try await parties.receiver.settle()
            try await parties.receiver.drainJobs()

            // Assert
            await parties.stop()
            #expect(stateWhileWaiting == .importing)
            #expect(storedWhileWaiting.isEmpty)
            #expect(aliceWhileWaiting == nil)
            #expect(try await DeviceRows.provenances(of: shared, on: parties.receiver) == Array(repeating: .historyBundle, count: 3))
            #expect(try await BundleRows.state(room: room, inviter: parties.alice.userID, on: parties.receiver) == .imported)
        }
    }

    /// The joins come first and the bundles after them: bob's device, which knows alice's devices, reports a join from
    /// her invite to one room now and to another 25 hours ago, then receives a bundle for each. The bundle of the
    /// recent join is importable as soon as it arrives and is imported; the other stays `stored`, because its join is
    /// outside the 24-hour window, and the drain removes that closed window while keeping the open one.
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(4)))
    func bundleArrivingAfterItsJoinIsImportedWithinTheWindowOnly() async throws {
        try await HistoryScenario.with { scenario in
            // Arrange
            let parties = try await BundleParties.prepare(in: scenario)
            let recent = try RoomId("!recent:example.org")
            let old = try RoomId("!old:example.org")
            let recentSessions = try await SessionSeeds.plant(2, in: recent, on: parties.sender, shared: .shared)
            let oldSessions = try await SessionSeeds.plant(2, in: old, on: parties.sender, shared: .shared)
            try await parties.receiver.track([parties.alice.userID])
            let now = try parties.receiverNow()
            try await parties.receiver.store.write { txn throws(StoreFailure) in
                _ = try HistoryBundles.joined(recent, invitedBy: parties.alice.userID, at: now, in: &txn)
                _ = try HistoryBundles.joined(old, invitedBy: parties.alice.userID, at: now.advanced(by: .seconds(-25 * 3_600)), in: &txn)
            }

            // Act
            try await parties.share(recent)
            let recentOnArrival = try await BundleRows.state(room: recent, inviter: parties.alice.userID, on: parties.receiver)
            try await parties.share(old)
            let oldOnArrival = try await BundleRows.state(room: old, inviter: parties.alice.userID, on: parties.receiver)
            try await parties.receiver.drainJobs()

            // Assert
            await parties.stop()
            #expect(recentOnArrival == .importing)
            #expect(oldOnArrival == .stored)
            #expect(try await BundleRows.state(room: recent, inviter: parties.alice.userID, on: parties.receiver) == .imported)
            #expect(try await DeviceRows.provenances(of: recentSessions, on: parties.receiver) == Array(repeating: .historyBundle, count: 2))
            #expect(try await BundleRows.state(room: old, inviter: parties.alice.userID, on: parties.receiver) == .stored)
            #expect(try await DeviceRows.provenances(of: oldSessions, on: parties.receiver).isEmpty)
            #expect(try await BundleRows.join(recent, inviter: parties.alice.userID, on: parties.receiver) == .joined(at: now))
            #expect(try await BundleRows.join(old, inviter: parties.alice.userID, on: parties.receiver) == .notRecorded)
        }
    }
}

/// Alice's sharing Fabric device and bob's receiving one, which bob's nio device has cross-signed, so alice's shares
/// reach it (EI 1.30 step 6).
struct BundleParties: Sendable {
    /// Alice, the inviter.
    let alice: TestAccount
    /// Bob, the invitee.
    let bob: TestAccount
    /// Alice's device, which shares.
    let sender: BackupDevice
    /// Bob's Fabric device, which receives; its rooms read as encrypted (their state applied).
    let receiver: BackupDevice
    /// Bob's nio device, holding his cross-signing identity.
    let nio: NioPeer

    /// Registers alice and bob, creates both Fabric devices and bob's nio device, and has nio cross-sign bob's identity
    /// and his Fabric device; the receiver has synced once, so it knows the homeserver's clock.
    static func prepare(in scenario: HistoryScenario) async throws -> BundleParties {
        let alice = try await scenario.register("alice")
        let bob = try await scenario.register("bob")
        let bobFabric = try await scenario.secondDevice(of: bob)
        let sender = try await scenario.device(for: alice, key: "0123456789abcdef0123456789abcdef")
        let encrypted = RoomEncryptionFact.encrypted(
            RoomEncryptionParameters(algorithm: .megolmV1, period: .specDefault, messages: .specDefault), downgrade: .none)
        let receiver = try await scenario.device(
            for: bobFabric, key: "fedcba9876543210fedcba9876543210", facts: SharedHistoryFacts(roomEncryption: encrypted))
        let nio = try await scenario.nio(bob)
        _ = try await nio.peer.send("ext_ei_bundle_count", [:])
        _ = try await nio.peer.send("ext_ei_verify_identity", ["sign_self": true])
        _ = try await nio.peer.send("ext_ei_verify_sign_device", ["device_id": .string(bobFabric.deviceID.rawValue)])
        try await receiver.sync()
        return BundleParties(alice: alice, bob: bob, sender: sender, receiver: receiver, nio: nio)
    }

    /// Alice shares `room`'s history with bob, and bob's Fabric device syncs the bundle in.
    func share(_ room: RoomId) async throws {
        let sharing = HistorySharing(creator: sender.creator)
        try await sender.store.write { txn throws(StoreFailure) in _ = try sharing.share(room, with: bob.userID, in: &txn) }
        try await sender.settle()
        try await receiver.sync()
    }

    /// The homeserver's time as bob's Fabric device knows it.
    func receiverNow() throws -> ServerInstant {
        guard case .known(let now) = receiver.clock.now() else {
            throw BundlePartiesError.clockUnknown
        }
        return now
    }

    /// Stops bob's nio device.
    func stop() async {
        await nio.stop()
    }
}

/// Why the bundle parties could not go on.
enum BundlePartiesError: Error {
    /// The receiving device has not seen the homeserver's clock.
    case clockUnknown
}

/// Reads of a device's received bundles and recorded joins.
enum BundleRows {
    /// The state of the bundle `inviter` sent for `room`, if one is held.
    static func state(room: RoomId, inviter: UserId, on device: BackupDevice) async throws -> BundleState? {
        try await device.store.read { txn throws(StoreFailure) in
            guard case .interned(let roomNid) = try txn.lookup(room), case .interned(let inviterNid) = try txn.lookup(inviter) else {
                return nil
            }
            return try PendingBundleStore.bundle(room: roomNid, inviter: inviterNid, in: txn)?.state
        }
    }

    /// The join from `inviter`'s invite to `room` the device still records.
    static func join(_ room: RoomId, inviter: UserId, on device: BackupDevice) async throws -> RecordedJoin {
        try await device.store.write { txn throws(StoreFailure) in try BundleJoinWindows.join(room, inviter: inviter, in: txn) }
    }
}
