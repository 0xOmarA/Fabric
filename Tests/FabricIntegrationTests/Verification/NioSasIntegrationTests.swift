import FabricCore
import FabricCrypto
import FabricE2EE
import FabricJSON
import FabricStore
import FabricTestHarness
import FabricTestScratchTesting
import Foundation
import Testing

/// SAS with matrix-nio 0.26, which has only the legacy request-less to-device SAS with the `hkdf-hmac-sha256`
/// name (N1; verification report mode 10). nio sends every event twice; Fabric must treat the copies as
/// duplicates. Level L1: nio computes the codes and checks Fabric's MAC with its own vodozemac-backed SAS. nio
/// 0.26 sends its commitment as hex and its MACs in standard Base64 under the legacy name, which Fabric speaks to
/// such a peer; its emoji are not comparable (it re-reads vodozemac's emoji indices as bytes), so the decimals,
/// which it takes from vodozemac unchanged, are the codes compared (the emoji are compared against vodozemac in
/// `SelfVerificationRelayTests`). Every step is one sync of each side, in order: what a side reacts to is on the server
/// before it syncs, so nothing long-polls and nothing waits on a deadline.
@Suite(.scratchDirectory)
struct NioSasIntegrationTests {
    /// nio starts, Fabric's user accepts, and both confirm the same codes: each side verifies the other's device;
    /// then Fabric starts with nio, nio accepts, and again both verify. No event copy cancels either flow.
    @Test(.reservedServerSlots(1))
    func nioSasAsInitiatorAndResponderWithDuplicatedEvents() async throws {
        try await VerificationScenario.with { scenario in
            // Arrange
            let bob = try await scenario.register("bob")
            let nio = try await scenario.driver(bob)
            try await nio.nioTrack(scenario.alice.userID)
            try await scenario.device.track([bob.userID])
            let alice = scenario.alice
            let device = scenario.device
            let bobDevice = VerifiedSubjects(user: bob.userID, device: bob.deviceID, masterKey: nil)

            // Act
            let incoming = try await nio.nioSasStart(alice.userID, device: alice.deviceID, duplicate: true)
            let incomingFlow = try FlowID(incoming)
            try await device.syncExpecting(incomingFlow, "legacy start") { if case .requested = $0 { true } else { false } }
            try await device.write { service, txn throws(StoreFailure) in try service.perform(.accept, on: incomingFlow, in: &txn) }
            try await nio.nioSasSync(duplicate: true)
            try await device.syncExpecting(incomingFlow, "comparing") { if case .sasComparing = $0 { true } else { false } }
            try await nio.nioSasSync(duplicate: true)
            let incomingCodes = try await Self.codes(of: incomingFlow, on: device)
            let nioIncomingCodes = try await nio.nioSasCodes(incoming)
            try await nio.nioSasConfirm(incoming, duplicate: true)
            try await device.write { service, txn throws(StoreFailure) in try service.perform(.confirmSas, on: incomingFlow, in: &txn) }
            try await device.syncExpecting(incomingFlow, "verified") { if case .done = $0 { true } else { false } }
            try await nio.nioSasSync(duplicate: true)
            let nioIncoming = try await nio.nioSasState(incoming)

            guard case .started(let outgoingFlow) = try await device.write({ service, txn throws(StoreFailure) in
                try service.start(.legacyDevice(bob.userID, bob.deviceID), in: &txn)
            }) else {
                Issue.record("the legacy start was refused")
                return
            }
            let outgoing = outgoingFlow.rawValue
            try await nio.nioSasSync(duplicate: true)
            try await nio.nioSasAccept(outgoing, duplicate: true)
            try await device.syncExpecting(outgoingFlow, "key sent") { if case .sasNegotiating(.keySent) = $0 { true } else { false } }
            try await nio.nioSasSync(duplicate: true)
            try await device.syncExpecting(outgoingFlow, "comparing") { if case .sasComparing = $0 { true } else { false } }
            let outgoingCodes = try await Self.codes(of: outgoingFlow, on: device)
            let nioOutgoingCodes = try await nio.nioSasCodes(outgoing)
            try await device.write { service, txn throws(StoreFailure) in try service.perform(.confirmSas, on: outgoingFlow, in: &txn) }
            try await nio.nioSasSync(duplicate: true)
            try await nio.nioSasConfirm(outgoing, duplicate: true)
            try await device.syncExpecting(outgoingFlow, "verified") { if case .done = $0 { true } else { false } }
            let nioOutgoing = try await nio.nioSasState(outgoing)

            // Assert
            await nio.nio.stop()
            #expect(incomingCodes?.decimals == nioIncomingCodes.decimals)
            #expect(try await device.phase(incomingFlow) == .done(.verified(bobDevice)))
            #expect(nioIncoming == NioSasState(verified: true, canceled: false, deviceVerified: true))
            #expect(outgoingCodes?.decimals == nioOutgoingCodes.decimals)
            #expect(try await device.phase(outgoingFlow) == .done(.verified(bobDevice)))
            #expect(nioOutgoing == NioSasState(verified: true, canceled: false, deviceVerified: true))
        }
    }

    /// The codes a flow shows, as table indices and numbers.
    private static func codes(of flow: FlowID, on device: VerificationDevice) async throws -> DriverCodes? {
        guard case .sasComparing(let display) = try await device.flow(flow)?.phase, let emoji = display.codes.emoji,
            let decimals = display.codes.decimals
        else {
            return nil
        }
        return DriverCodes(emoji: emoji.indices, decimals: [decimals.first, decimals.second, decimals.third])
    }
}
