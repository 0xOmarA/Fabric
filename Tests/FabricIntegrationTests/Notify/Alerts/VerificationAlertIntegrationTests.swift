import FabricCore
import FabricE2EE
import FabricJSON
import FabricNotify
import FabricStore
import FabricTestScratchTesting
import FabricTestServer
import FabricTestTime
import Foundation
import Testing

/// The integration variant of PN-S49 (attack R1-B10, R2-NOTIFICATIONS-13): a second device of the user, cross-signed
/// by the user's published identity, asks Fabric's device to verify over to-device; the flow EI records in phase
/// `requested` raises exactly one `verificationRequest` notification in the same transaction, and the notification is
/// withdrawn when the flow leaves `requested`, whether the requester cancels or the user accepts. The to-device traffic
/// runs over the in-memory relay on the manual clock, so every step is one delivery and one sync; level L3 for the
/// framework messages (the test's reading of the spec), and the to-device transport through a real server is the
/// subject of `NioSasIntegrationTests`. The agent-only system variant with the `Date`-shifted expiry runs in W11.6.
@Suite(.scratchDirectory, .scenarioAudit)
struct VerificationAlertIntegrationTests {
    /// Request one is cancelled by the driver and request two is accepted on Fabric; each had one notification naming
    /// the other device, presented while `requested` with the flow's own expiry, and withdrawn once the flow left
    /// `requested` (the driver receives Fabric's one ready for the accepted one).
    @Test func verificationFlowLeavingRequestedWithdrawsItsAlert() async throws {
        try await AlertScenario.with { scenario in
            // Arrange
            let driver = try await scenario.driverOnAnotherDevice()
            let device = scenario.device
            try await device.track([scenario.alice])
            let cancelled = try FlowID("pn-s49-cancelled")
            let accepted = try FlowID("pn-s49-accepted")

            // Act
            try await Self.request(cancelled, from: driver, scenario)
            let whileCancelledRequested = try await device.alert(.verificationFlow(cancelled.rawValue))
            let cancelledExpiry = try await device.flow(cancelled)?.expiresAt
            driver.send("m.key.verification.cancel", content: ["transaction_id": .string(cancelled.rawValue), "code": "m.user", "reason": "changed my mind"])
            try await device.syncExpecting(cancelled, "the cancel applies") { if case .done = $0 { true } else { false } }
            let afterCancel = try await device.alert(.verificationFlow(cancelled.rawValue))
            try await Self.request(accepted, from: driver, scenario)
            let whileAcceptedRequested = try await device.alert(.verificationFlow(accepted.rawValue))
            try await device.perform(.accept, on: accepted)
            let readies = driver.received("m.key.verification.ready")
            let afterAccept = try await device.alert(.verificationFlow(accepted.rawValue))

            // Assert
            let text = NotificationText.verificationRequest(account: AccountLabel(user: scenario.alice), requester: .ownDevice(driver.device), supportedMethod: true)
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
            #expect(readies.map(\.transaction) == [accepted.rawValue])
            #expect(afterAccept.presented.map(\.state) == [.withdrawn])
            #expect(afterAccept.row?.state == .withdrawn)
        }
    }

    /// The driver sends a request for `flow` to Fabric's device, stamped with the homeserver's time, and Fabric syncs
    /// once, recording the flow `requested`.
    private static func request(_ flow: FlowID, from driver: RelayDriver, _ scenario: AlertScenario) async throws {
        driver.send(
            "m.key.verification.request",
            content: [
                "transaction_id": .string(flow.rawValue), "from_device": .string(driver.device.rawValue), "methods": ["m.sas.v1"],
                "timestamp": .number(JSONNumber(scenario.relay.now.milliseconds)),
            ])
        try await scenario.device.syncExpecting(flow, "the request is recorded") { if case .requested = $0 { true } else { false } }
    }
}
