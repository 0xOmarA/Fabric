import FabricCore
import FabricE2EE
import FabricJSON
import FabricStore
import FabricTestHarness
import FabricTestScratchTesting
import Foundation
import Testing

/// Who may verify and who may receive secrets among a user's own devices (C70; EI 1.24, element-web#25720):
/// the vodozemac driver plays the other own devices. Level L3 for the framework messages (weaker oracle: the
/// driver's reading of the spec), L1 for Olm (nio decrypts or never receives the secret) and for the identity
/// (tuwunel holds it).
@Suite(.scratchDirectory)
struct VerifierRulesIntegrationTests {
    /// The user's identity exists but neither Fabric's device nor the driver's device is cross-signed or holds the
    /// self-signing key: Fabric refuses to start self-verification (no verifier), ignores the driver's request
    /// without a prompt or an answer, and once the driver's device is signed, the same kind of request becomes a
    /// prompt.
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(3)))
    func freshUnverifiedDevicesCannotVerifyEachOther() async throws {
        try await VerificationScenario.with { scenario in
            // Arrange
            let driver = try await scenario.driver(try await scenario.anotherDevice(of: scenario.alice))
            _ = try await driver.identity(signSelf: false)
            try await scenario.device.track([scenario.alice.userID])
            let request: @Sendable (String) async throws -> Void = { txn in
                try await driver.send(
                    "m.key.verification.request", to: scenario.alice.userID, device: scenario.alice.deviceID,
                    content: [
                        "transaction_id": .string(txn), "from_device": .string(driver.account.deviceID.rawValue), "methods": ["m.sas.v1"],
                        "timestamp": .number(JSONNumber(try scenario.device.now().milliseconds)),
                    ])
            }

            // Act
            let started = try await scenario.device.write { service, txn throws(StoreFailure) in try service.start(.ownDevices, in: &txn) }
            try await request("fresh-unsigned")
            try await scenario.device.syncUntilPlaintext(1)
            let promptsWhileUnsigned = try await scenario.device.requestedFlows()
            let flowsWhileUnsigned = try await scenario.device.flows()
            let answers = try await driver.drain(wait: .seconds(1))
            try await driver.signDevice(driver.account.deviceID)
            try await scenario.device.track([scenario.alice.userID])
            try await request("fresh-signed")
            try await scenario.device.syncUntilPlaintext(1)
            let promptsOnceSigned = try await scenario.device.requestedFlows()

            // Assert
            await driver.nio.stop()
            #expect(started == .refused(.noVerifierAvailable))
            #expect(promptsWhileUnsigned.isEmpty)
            #expect(flowsWhileUnsigned.isEmpty)
            #expect(!answers.contains { $0.hasPrefix("m.key.verification.") })
            #expect(promptsOnceSigned.map(\.id.rawValue) == ["fresh-signed"])
            #expect(promptsOnceSigned.first?.requester == .ownDevice(driver.account.deviceID))
        }
    }

    /// Fabric holds the self-signing key. An own device not cross-signed by it asks for the key and gets nothing;
    /// the cross-signed device asks the same and receives, over Olm, the very seed of the published key.
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(3)))
    func secretsNeverSentToUncrossSignedOwnDevice() async throws {
        try await VerificationScenario.with { scenario in
            // Arrange
            let verifier = try await scenario.fabricAsVerifier()
            let stranger = try await scenario.driver(try await scenario.anotherDevice(of: scenario.alice))
            try await scenario.device.track([scenario.alice.userID])
            let name = "m.cross_signing.self_signing"

            // Act
            let refusedRequest = try await stranger.secretRequest(name, to: scenario.alice.userID, device: scenario.alice.deviceID)
            let answeredRequest = try await verifier.holder.secretRequest(name, to: scenario.alice.userID, device: scenario.alice.deviceID)
            try await scenario.device.syncUntilPlaintext(2)
            try await scenario.device.answerSecretRequests()
            let toStranger = try await stranger.secretReceived(refusedRequest)
            let toVerifier = try await verifier.holder.secretReceived(answeredRequest, timeout: .seconds(20))
            let counts = try await scenario.device.store.read { txn throws(StoreFailure) in
                [try IncomingRequestStore.count(in: .refused, in: txn), try IncomingRequestStore.count(in: .answered, in: txn)]
            }

            // Assert
            await stranger.nio.stop()
            await verifier.holder.nio.stop()
            #expect(toStranger == nil)
            #expect(toVerifier == verifier.identity.selfSigningSeed)
            #expect(counts == [1, 1])
        }
    }
}
