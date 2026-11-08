import FabricCore
import FabricCrypto
import FabricE2EE
import FabricJSON
import FabricStore
import FabricTestScratchTesting
import FabricTestServer
import FabricTestTime
import FabricWork
import Foundation
import Testing

/// Identity pins (EI 1.23; verification report mode 7) over the in-memory to-device relay: another user's master key is
/// pinned on first sight, and a reset of that identity shows at Fabric's next sync, without a restart, once the batch
/// names the user in `device_lists.changed`. bob's identities are `TestIdentity`s the test publishes; his device is a
/// relay driver signed by each in turn. Verifying a changed identity by SAS (vodozemac on bob's side, level L2 for the
/// MACs) releases the sends its change blocked (EI 1.18). Weaker oracle for the change signal: the relay's reading of
/// the spec, where tuwunel's was the old oracle.
@Suite(.scratchDirectory)
struct IdentityPinRelayTests {
    /// bob's identity is pinned on first sight; bob resets it; the next sync shows the change unacknowledged, and
    /// acknowledging it pins the new key.
    @Test func peerIdentityResetIsShownAtTheNextSyncOverTheRelay() async throws {
        try await RelayScenario.with { scenario in
            // Arrange
            let bob = try await Self.bobPublished(scenario)
            let before = try await Self.identity(of: bob.user, on: scenario.device)

            // Act
            let reset = try await Self.reset(bob, scenario)
            let after = try await Self.identity(of: bob.user, on: scenario.device)
            try await scenario.device.store.write { txn throws(StoreFailure) in try IdentityPins.acknowledge(bob.user, in: &txn) }
            let acknowledged = try await Self.identity(of: bob.user, on: scenario.device)
            let user = bob.user
            let pinned = try await scenario.device.store.read { txn throws(StoreFailure) in
                guard case .interned(let nid) = try txn.lookup(user) else { return PinLookup.confirmedAbsent }
                return try IdentityPins.pin(of: nid, in: txn)
            }

            // Assert
            #expect(before == .pinned)
            #expect(after == .changedUnacknowledged)
            #expect(acknowledged == .pinned)
            #expect(pinned == .found(StoredPin(masterKey: reset.master.publicKey.bytes, state: .pinned, previousKey: nil)))
        }
    }

    /// bob's identity is verified (the pin a completed verification writes, set here directly: weaker oracle for how it
    /// became verified); bob resets it; the next sync shows `verifiedThenChanged`, the stronger warning.
    @Test func verifiedPeerIdentityResetIsShownAsVerifiedThenChangedOverTheRelay() async throws {
        try await RelayScenario.with { scenario in
            // Arrange
            let first = try TestIdentity(user: try UserId("@bob:fabric.test"))
            let bob = try await Self.bobPublished(scenario, identity: first)
            let user = bob.user
            let master = first.master.publicKey
            let marked = try await scenario.device.store.write { txn throws(StoreFailure) in try IdentityPins.markVerified(user, master: master, in: &txn) }

            // Act
            _ = try await Self.reset(bob, scenario)
            let after = try await Self.identity(of: bob.user, on: scenario.device)

            // Assert
            #expect(marked == .written)
            #expect(after == .verifiedThenChanged)
        }
    }

    /// bob resets his identity, which blocks alice's send to him (a send gated as DC's is, parked `blockedByPolicy`);
    /// bob's device then requests verification by to-device and alice verifies bob by SAS, the MAC covering the new
    /// master key: the verification marks the new key verified and, in the same transaction, reopens the send, which then
    /// goes out (EI 1.18: verifying unparks it).
    @Test func verifyingAChangedPeerBySasReleasesTheSendItBlockedOverTheRelay() async throws {
        try await RelayScenario.with { scenario in
            // Arrange
            let bob = try await Self.bobPublished(scenario)
            let reset = try await Self.reset(bob, scenario)
            let device = scenario.device
            let changed = try await Self.identity(of: bob.user, on: device)
            let room = try RoomId("!direct:fabric.test")
            device.rooms.set(room, joined: [scenario.alice, bob.user])
            let send = try await GatedSends.insert(in: room, gatedBy: [bob.user], parking: .blockedByPolicy, kinds: device.kinds, store: device.store)
            try await device.settle()
            let parked = try await Self.park(of: send, in: device.store)
            let master = reset.master.publicKey.base64

            // Act
            let run = try await RelaySas.driverRequests(scenario, with: bob, txn: "release-by-verification")
            try await run.driverSendsMac([
                MacEntry(id: "ed25519:\(bob.device.rawValue)", value: bob.deviceKey), MacEntry(id: "ed25519:\(master)", value: master),
            ])
            let afterVerification = try await GatedSends.state(of: send, in: device.store)

            // Assert
            #expect(changed == .changedUnacknowledged)
            #expect(parked == GatedPark(state: .parked, reason: .known(.blockedByPolicy)))
            #expect(
                try await device.phase(run.flow)
                    == .done(.verified(VerifiedSubjects(user: bob.user, device: bob.device, masterKey: reset.master.publicKey))))
            #expect(try await Self.identity(of: bob.user, on: device) == .verified)
            #expect(afterVerification == nil)
        }
    }

    /// bob's device on the relay, signed by `identity` (a new one by default), with the identity published and Fabric
    /// tracking bob, so the identity is pinned.
    private static func bobPublished(_ scenario: RelayScenario, identity: TestIdentity? = nil) async throws -> RelayDriver {
        let user = try UserId("@bob:fabric.test")
        let first = try identity ?? TestIdentity(user: user)
        let bob = try await scenario.driver("BOBDEV", of: user)
        try scenario.relay.publish(first)
        try await bob.publish(signedBy: first.selfSigning)
        try await scenario.device.track([user])
        return bob
    }

    /// bob publishes a new identity and signs his device with it; the next batch names him as changed and Fabric syncs.
    private static func reset(_ bob: RelayDriver, _ scenario: RelayScenario) async throws -> TestIdentity {
        let reset = try TestIdentity(user: bob.user)
        try scenario.relay.publish(reset)
        try await bob.publish(signedBy: reset.selfSigning)
        scenario.relay.markChanged(bob.user)
        try await scenario.device.sync()
        return reset
    }

    /// The state and park reason of the gated send `id`.
    private static func park(of id: IntentID, in store: E2EEStore) async throws -> GatedPark? {
        try await store.read { snapshot throws(StoreFailure) -> GatedPark? in
            guard case .found(let header) = try IntentRecords.header(of: id, in: snapshot) else {
                return nil
            }
            return GatedPark(state: header.state, reason: header.parkReason)
        }
    }

    /// The identity state of `user` on `device`.
    private static func identity(of user: UserId, on device: VerificationDevice) async throws -> UserIdentityState {
        try await device.store.read { txn throws(StoreFailure) in try TrustGraph.userIdentity(of: user, in: txn) }
    }
}

/// A gated send's state and park reason.
private struct GatedPark: Sendable, Equatable {
    /// The intent's state.
    let state: IntentState
    /// Why it is parked.
    let reason: ReasonColumn<ParkReason>
}
