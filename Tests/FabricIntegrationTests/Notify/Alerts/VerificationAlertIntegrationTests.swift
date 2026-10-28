import FabricCore
import FabricE2EE
import FabricJSON
import FabricNotify
import FabricStore
import FabricTestHarness
import FabricTestScratchTesting
import Foundation
import Testing

/// The integration variant of PN-S49 (attack R1-B10, R2-NOTIFICATIONS-13): a second device of the user, the EI
/// verification driver (nio) holding the user's published identity and cross-signed by it, asks Fabric's device to
/// verify over to-device; the flow EI records in phase
/// `requested` raises exactly one `verificationRequest` notification in the same transaction, and the notification
/// is withdrawn when the flow leaves `requested`, whether the requester cancels or the user accepts. Level L1 for the
/// to-device transport (tuwunel, nio), L3 for the framework messages (the driver's reading of the spec); the agent-only
/// system variant with the `Date`-shifted expiry runs in W11.6.
@Suite(.scratchDirectory)
struct VerificationAlertIntegrationTests {
    /// Request one is cancelled by the driver and request two is accepted on Fabric; each had one notification naming
    /// the other device, presented while `requested` with the flow's own expiry, and withdrawn once the flow left
    /// `requested` (the driver receives Fabric's ready for the accepted one).
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(3)))
    func verificationFlowLeavingRequestedWithdrawsItsAlert() async throws {
        try await AlertScenario.with { scenario in
            // Arrange
            let driver = try await scenario.driverOnAnotherDevice()
            _ = try await driver.identity()
            let device = scenario.device
            try await device.track([scenario.alice.userID])
            let cancelled = try FlowID("pn-s49-cancelled")
            let accepted = try FlowID("pn-s49-accepted")

            // Act
            try await Self.request(cancelled, from: driver, scenario)
            let whileCancelledRequested = try await device.alert(.verificationFlow(cancelled.rawValue))
            let cancelledExpiry = try await device.flow(cancelled)?.expiresAt
            try await driver.send(
                "m.key.verification.cancel", to: scenario.alice.userID, device: scenario.alice.deviceID,
                content: ["transaction_id": .string(cancelled.rawValue), "code": "m.user", "reason": "changed my mind"])
            try await device.waitForPhase(cancelled, "the cancel applies") { if case .done = $0 { true } else { false } }
            let afterCancel = try await device.alert(.verificationFlow(cancelled.rawValue))
            try await Self.request(accepted, from: driver, scenario)
            let whileAcceptedRequested = try await device.alert(.verificationFlow(accepted.rawValue))
            try await device.perform(.accept, on: accepted)
            try await device.settle()
            let ready = try await driver.await("m.key.verification.ready", flow: accepted.rawValue)
            let afterAccept = try await device.alert(.verificationFlow(accepted.rawValue))
            await driver.nio.stop()

            // Assert
            let text = NotificationText.verificationRequest(account: AccountLabel(user: scenario.alice.userID), requester: .ownDevice(driver.account.deviceID), supportedMethod: true)
            #expect(whileCancelledRequested.presented.map(\.state) == [.pending])
            #expect(whileCancelledRequested.presented.map { $0.request?.text } == [text])
            #expect(whileCancelledRequested.presented.map { $0.request?.category } == [.verificationRequest])
            #expect(whileCancelledRequested.row?.state == .shown)
            #expect(whileCancelledRequested.expiresAt != nil)
            #expect(whileCancelledRequested.expiresAt == cancelledExpiry?.milliseconds)
            #expect(afterCancel.presented.map(\.state) == [.withdrawn])
            #expect(afterCancel.row?.state == .withdrawn)
            #expect(whileAcceptedRequested.presented.map(\.state) == [.pending])
            #expect(whileAcceptedRequested.presented.map { $0.request?.text } == [text])
            #expect((try? JSONDocument.parse(ready.encoded()).root.decode(String.self, at: "transaction_id")) == accepted.rawValue)
            #expect(afterAccept.presented.map(\.state) == [.withdrawn])
            #expect(afterAccept.row?.state == .withdrawn)
        }
    }

    /// The driver sends a request for `flow` to Fabric's device, stamped with the homeserver's time, and Fabric syncs
    /// until the flow is `requested`.
    private static func request(_ flow: FlowID, from driver: VerifyDriver, _ scenario: AlertScenario) async throws {
        try await driver.send(
            "m.key.verification.request", to: scenario.alice.userID, device: scenario.alice.deviceID,
            content: [
                "transaction_id": .string(flow.rawValue), "from_device": .string(driver.account.deviceID.rawValue), "methods": ["m.sas.v1"],
                "timestamp": .number(JSONNumber(try scenario.device.now().milliseconds)),
            ])
        try await scenario.device.waitForPhase(flow, "the request is recorded") { if case .requested = $0 { true } else { false } }
    }
}
