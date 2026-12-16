import FabricCore
import FabricCrypto
import FabricE2EE
import FabricProtocol
import FabricTestTime
import Testing

/// Both devices start SAS at once while this device's start is still held because it does not have the other device's
/// keys yet (`startHeld`: the user pressed Compare Emoji before the query of the other device's list answered). This
/// device's start never went out, so there is no tie to break: it takes the other device's start, even when its own
/// device ID sorts first and would win a tie, and sends its accept once the keys arrive; it never sends its own start
/// afterwards. The design suite's capability test of two starts at once waited for this device's start in that case and
/// came to rest (the owner's checkout, 15 November); the person sees one sheet go on to the numbers.
struct VerificationHeldStartTests {
    /// `AAADEV` holds its start for `ZZZDEV`'s keys; `ZZZDEV`'s start arrives: `AAADEV` holds an accept of it, sends
    /// nothing, and once the list answers with `ZZZDEV` sends that accept as the accepter, never a start.
    @Test func aHeldStartGivesWayToTheOtherDevicesStartAndAcceptsItOnceTheKeysArrive() throws {
        // Arrange
        var generator = SplitMix64(seed: 31)
        let smaller = try PartyKeys(user: "@alice:fabric.test", device: "AAADEV", using: &generator)
        let larger = PartyKeys(user: smaller.user, device: try DeviceId("ZZZDEV"), deviceKey: try Ed25519PrivateKey.generate(using: &generator), master: smaller.master)
        var low = try MachineFixtures.party(smaller, peer: larger, peerDevice: larger.device, pinned: nil, phase: MachineFixtures.readyForEverything, using: &generator)
        var high = try MachineFixtures.party(larger, peer: smaller, peerDevice: smaller.device, pinned: nil, phase: MachineFixtures.readyForEverything, using: &generator)
        let listed = low.peer
        low.peer = PeerSnapshot(
            devices: listed.devices.filter { $0.key != larger.device }, masterKey: listed.masterKey, crossSigningKeys: listed.crossSigningKeys,
            listing: .queryDue)
        let pressed = low.apply(.action(.startSas))
        let theirs = try #require(high.outgoing(high.apply(.action(.startSas))).first)

        // Act
        let atTheirStart = low.apply(.message(theirs))
        low.peer = listed
        let answered = low.apply(.deviceListAnswered)

        // Assert
        #expect(pressed.phase == .sasNegotiating(.startHeld))
        #expect(pressed.effects.isEmpty)
        guard case .sasNegotiating(.acceptHeld) = atTheirStart.phase else {
            Issue.record("the held start did not give way: \(atTheirStart.phase)")
            return
        }
        #expect(atTheirStart.effects.isEmpty)
        guard case .sasNegotiating(.acceptSent(let agreement)) = answered.phase else {
            Issue.record("no accept once the keys arrived: \(answered.phase)")
            return
        }
        #expect(agreement.side == .accepter)
        #expect(answered.effects.contains { if case .send(.accept, to: .peer) = $0 { true } else { false } })
        #expect(!answered.effects.contains { if case .send(.start, to: .peer) = $0 { true } else { false } })
    }
}
