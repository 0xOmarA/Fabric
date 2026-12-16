import FabricCore
import FabricCrypto
import FabricE2EE
import FabricProtocol
import FabricTestTime
import Testing

/// A second message of the comparison's own steps never cancels a comparison in progress (DC transition rules): while the
/// user compares the codes, or after they confirmed them, another key or a MAC after the one kept is ignored, and the
/// user's confirmation still sends this device's MAC and checks the first MAC. Each test forces its order of arrival on
/// one machine. Weaker oracle: Fabric's own machine, with the peer's messages computed by the fixtures.
struct VerificationSecondStepMessageTests {
    /// The other device's MAC arrives while the user compares, then another MAC of it; the user confirms: the comparison
    /// stays open through the second MAC, the confirmation sends this device's MAC, and the first MAC verifies the device.
    @Test func aSecondMacWhileComparingLeavesTheComparisonOpenAndTheConfirmationVerifies() throws {
        // Arrange
        var generator = SplitMix64(seed: 60)
        let alice = try MachineFixtures.alice(using: &generator)
        let bob = try MachineFixtures.bob(using: &generator)
        let bobEphemeral = try Curve25519PrivateKey.generate(using: &generator)
        var comparing = try Self.comparing(alice, bob: bob, theirKey: bobEphemeral.publicKey, using: &generator)
        let device = MacKey(id: "ed25519:\(bob.device.rawValue)", key: bob.deviceKey.publicKey.base64)
        let first = try MachineFixtures.peerMac(keys: [device], method: .hkdfHmacSha256V2, bobEphemeral: bobEphemeral, alice: comparing, bob: bob)
        let second = try MachineFixtures.peerMac(keys: [device], method: .hkdfHmacSha256, bobEphemeral: bobEphemeral, alice: comparing, bob: bob)

        // Act
        let early = comparing.apply(.message(MachineFixtures.message(.mac(first), from: bob.user, flow: comparing.identity.id)))
        let repeated = comparing.apply(.message(MachineFixtures.message(.mac(second), from: bob.user, flow: comparing.identity.id)))
        let confirmed = comparing.apply(.action(.confirmSas))

        // Assert
        #expect(Self.earlyMac(of: early.phase) == first)
        #expect(Self.earlyMac(of: repeated.phase) == first)
        #expect(repeated.effects.isEmpty)
        #expect(repeated.cancelCodes.isEmpty)
        #expect(Self.sendsMac(confirmed))
        #expect(confirmed.phase == .done(.verified(VerifiedSubjects(user: bob.user, device: bob.device, masterKey: nil))))
    }

    /// Another key of the other device arrives while the user compares, and again after they confirmed, before its MAC:
    /// neither cancels; the confirmation sends this device's MAC, and the MAC then verifies the device.
    @Test func anotherKeyWhileComparingOrAfterTheConfirmationNeverCancels() throws {
        // Arrange
        var generator = SplitMix64(seed: 61)
        let alice = try MachineFixtures.alice(using: &generator)
        let bob = try MachineFixtures.bob(using: &generator)
        let bobEphemeral = try Curve25519PrivateKey.generate(using: &generator)
        let otherKey = try Curve25519PrivateKey.generate(using: &generator).publicKey
        var comparing = try Self.comparing(alice, bob: bob, theirKey: bobEphemeral.publicKey, using: &generator)
        let device = MacKey(id: "ed25519:\(bob.device.rawValue)", key: bob.deviceKey.publicKey.base64)
        let mac = try MachineFixtures.peerMac(keys: [device], method: .hkdfHmacSha256V2, bobEphemeral: bobEphemeral, alice: comparing, bob: bob)
        let key = MachineFixtures.message(.key(SasKey(key: otherKey.base64)), from: bob.user, flow: comparing.identity.id)

        // Act
        let whileComparing = comparing.apply(.message(key))
        let confirmed = comparing.apply(.action(.confirmSas))
        let afterConfirming = comparing.apply(
            .message(MachineFixtures.message(.key(SasKey(key: bobEphemeral.publicKey.base64)), from: bob.user, flow: comparing.identity.id)))
        let verified = comparing.apply(.message(MachineFixtures.message(.mac(mac), from: bob.user, flow: comparing.identity.id)))

        // Assert
        #expect(Self.earlyMac(of: whileComparing.phase) == .some(nil))
        #expect(whileComparing.cancelCodes.isEmpty)
        #expect(Self.sendsMac(confirmed))
        #expect(afterConfirming.cancelCodes.isEmpty)
        #expect(afterConfirming.effects.isEmpty)
        #expect(verified.phase == .done(.verified(VerifiedSubjects(user: bob.user, device: bob.device, masterKey: nil))))
    }

    /// Alice comparing the codes of an exchange with bob's device, whose ephemeral key is `theirKey`, its keys fixed.
    private static func comparing(_ alice: PartyKeys, bob: PartyKeys, theirKey: Curve25519PublicKey, using generator: inout SplitMix64) throws
        -> MachineParty
    {
        let pinned = PinnedKeys(device: bob.device, deviceKey: bob.deviceKey.publicKey, masterKey: nil)
        let display = SasDisplay(agreement: MachineFixtures.agreement(mac: .v2), theirKey: theirKey, codes: SasCodes(emoji: nil, decimals: nil), earlyMac: nil)
        return try MachineFixtures.party(alice, peer: bob, peerDevice: bob.device, pinned: pinned, phase: .sasComparing(display), using: &generator)
    }

    /// The MAC kept in a comparing phase (`.some(nil)` while none is), `nil` in any other phase.
    private static func earlyMac(of phase: VerificationPhase) -> SasMac?? {
        guard case .sasComparing(let display) = phase else {
            return nil
        }
        return .some(display.earlyMac)
    }

    /// Whether `transition` sends this device's MAC.
    private static func sendsMac(_ transition: VerificationTransition) -> Bool {
        transition.effects.contains { effect in
            if case .send(.mac, _) = effect { true } else { false }
        }
    }
}
