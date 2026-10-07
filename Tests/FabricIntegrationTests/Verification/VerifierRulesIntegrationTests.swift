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

    /// Fabric's device is verified (the driver holding the identity cross-signed it, and Fabric trusts the master
    /// key, whose private part it holds) but does not hold the self-signing key, so it is no verifier (C70,
    /// element-meta#2642): self-verification asks only the driver, never the new unsigned device, and the new
    /// device's request is ignored without a prompt or an answer.
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(3)))
    func verifiedDeviceWithoutSelfSigningKeyIsNoVerifier() async throws {
        try await VerificationScenario.with { scenario in
            // Arrange
            let holder = try await scenario.driver(try await scenario.anotherDevice(of: scenario.alice))
            let identity = try await holder.identity()
            try await scenario.device.plantPrivateKeys([.master: identity.masterSeed])
            try await holder.signDevice(scenario.alice.deviceID)
            let newcomer = try await scenario.driver(try await scenario.anotherDevice(of: scenario.alice))
            try await scenario.device.track([scenario.alice.userID])
            let standing = try await scenario.device.store.read { txn throws(StoreFailure) in
                try TrustGraph.ownIdentity(of: scenario.device.own, secretStorage: .loaded(.notConfigured), in: txn)
            }

            // Act
            let started = try await scenario.device.write { service, txn throws(StoreFailure) in try service.start(.ownDevices, in: &txn) }
            try await scenario.device.settle()
            try await newcomer.send(
                "m.key.verification.request", to: scenario.alice.userID, device: scenario.alice.deviceID,
                content: [
                    "transaction_id": "from-newcomer", "from_device": .string(newcomer.account.deviceID.rawValue), "methods": ["m.sas.v1"],
                    "timestamp": .number(JSONNumber(try scenario.device.now().milliseconds)),
                ])
            try await scenario.device.syncUntilPlaintext(1)
            let prompts = try await scenario.device.requestedFlows()
            let toNewcomer = try await newcomer.drain(wait: .seconds(1))
            guard case .started(let flow) = started else {
                Issue.record("self-verification did not start: \(started)")
                return
            }
            let toHolder = try await holder.await("m.key.verification.request", flow: flow.rawValue)

            // Assert
            await holder.nio.stop()
            await newcomer.nio.stop()
            #expect(standing == .verified)
            #expect(prompts.isEmpty)
            #expect(!toNewcomer.contains { $0.hasPrefix("m.key.verification.") })
            #expect(try JSONDocument.parse(toHolder.encoded()).root.decode(String.self, at: "from_device") == scenario.alice.deviceID.rawValue)
        }
    }

    /// PN-S49's own-device request with no encrypted room anywhere and nothing tracked by the test: Fabric's device
    /// has synced once when a second device of alice appears and publishes the user's identity, signing itself with
    /// it; the next batches name alice in `device_lists.changed`, Fabric queries her list on its own, and the second
    /// device's request then becomes a prompt naming that device.
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(3)))
    func ownCrossSignedDeviceRequestPromptsWithoutAnyEncryptedRoom() async throws {
        try await VerificationScenario.with { scenario in
            // Arrange
            try await scenario.device.sync()
            try await scenario.device.settle()
            let driver = try await scenario.driver(try await scenario.anotherDevice(of: scenario.alice))
            _ = try await driver.identity()
            let alice = scenario.alice.userID
            let second = driver.account.deviceID
            try await scenario.device.syncUntil("the second device is stored") { txn throws(StoreFailure) in
                guard case .interned(let nid) = try txn.lookup(alice) else { return false }
                return try DeviceStore.devices(of: nid, in: txn).contains { $0.id == second }
            }

            // Act
            try await driver.send(
                "m.key.verification.request", to: alice, device: scenario.alice.deviceID,
                content: [
                    "transaction_id": "own-plain", "from_device": .string(second.rawValue), "methods": ["m.sas.v1"],
                    "timestamp": .number(JSONNumber(try scenario.device.now().milliseconds)),
                ])
            try await scenario.device.syncUntilPlaintext(1)
            let prompts = try await scenario.device.requestedFlows()
            await driver.nio.stop()

            // Assert
            #expect(prompts.map(\.id.rawValue) == ["own-plain"])
            #expect(prompts.first?.requester == .ownDevice(second))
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
