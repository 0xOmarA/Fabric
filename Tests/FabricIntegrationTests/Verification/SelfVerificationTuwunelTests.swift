import FabricCore
import FabricCrypto
import FabricE2EE
import FabricJSON
import FabricProtocol
import FabricStore
import FabricTestHarness
import FabricTestScratchTesting
import Foundation
import Testing

/// The server and nio parts of self-verification (C68; EI 1.24), the part the relay tests cannot prove: tuwunel carries
/// the SAS between Fabric and the EI driver (nio, vodozemac's SAS), nio's Olm delivers the self-signing key, and tuwunel
/// checks and lists the signature Fabric uploads for itself. Level L1 for Olm (nio encrypts) and the signature (tuwunel
/// verifies it on upload), L2 for the SAS MACs. Every step is one sync of each side, in order; the deadline and retry
/// logic around it runs in `SelfVerificationRelayTests`.
@Suite(.scratchDirectory)
struct SelfVerificationTuwunelTests {
    /// The driver, holding the published identity, verifies Fabric by SAS and answers its request for the self-signing
    /// key over Olm: Fabric decrypts nio's message, validates the key against the published one, signs its own device
    /// and reads the signature back from tuwunel, which lists it; Fabric holds the key from the secret share and keeps
    /// waiting for the master and user-signing keys.
    @Test(.reservedServerSlots(1))
    func selfSigningKeyFromNioIsUsedAndTuwunelListsFabricsSelfSignature() async throws {
        try await VerificationScenario.with { scenario in
            // Arrange
            let alice = scenario.alice
            let device = scenario.device
            let driver = try await scenario.driver(try await scenario.anotherDevice(of: alice))
            let identity = try await driver.identity()
            try await device.track([alice.userID])
            let started = try await device.write { service, txn throws(StoreFailure) in try service.start(.ownDevices, in: &txn) }
            guard case .started(let flow) = started else {
                Issue.record("self-verification did not start: \(started)")
                return
            }
            let txn = flow.rawValue
            _ = try await driver.await("m.key.verification.request", flow: txn)
            try await driver.send(
                "m.key.verification.ready", to: alice.userID, device: alice.deviceID,
                content: ["transaction_id": .string(txn), "from_device": .string(driver.account.deviceID.rawValue), "methods": ["m.sas.v1"]])
            try await device.syncExpecting(flow, "ready") { if case .ready = $0 { true } else { false } }
            try await device.write { service, txn throws(StoreFailure) in try service.perform(.startSas, on: flow, in: &txn) }
            let start = try await driver.await("m.key.verification.start", flow: txn)
            let driverKey = try await driver.sasCreate(txn)
            try await driver.send(
                "m.key.verification.accept", to: alice.userID, device: alice.deviceID,
                content: [
                    "transaction_id": .string(txn), "key_agreement_protocol": "curve25519-hkdf-sha256", "hash": "sha256",
                    "message_authentication_code": "hkdf-hmac-sha256.v2", "short_authentication_string": ["decimal", "emoji"],
                    "commitment": .string(try await driver.sasCommitment(txn, start: start)),
                ])
            try await device.syncExpecting(flow, "key sent") { if case .sasNegotiating(.keySent) = $0 { true } else { false } }
            let fabricKey = try JSONDocument.parse(try await driver.await("m.key.verification.key", flow: txn).encoded()).root.decode(String.self, at: "key")
            try await driver.sasEstablish(txn, key: fabricKey)
            try await driver.send(
                "m.key.verification.key", to: alice.userID, device: alice.deviceID, content: ["transaction_id": .string(txn), "key": .string(driverKey)])
            try await device.syncExpecting(flow, "comparing") { if case .sasComparing = $0 { true } else { false } }
            try await device.write { service, txn throws(StoreFailure) in try service.perform(.confirmSas, on: flow, in: &txn) }
            _ = try await driver.await("m.key.verification.mac", flow: txn)
            let mac = try await driver.sasMac(
                txn, sender: [alice.userID.rawValue, driver.account.deviceID.rawValue], receiver: [alice.userID.rawValue, alice.deviceID.rawValue],
                keys: [
                    MacEntry(id: "ed25519:\(driver.account.deviceID.rawValue)", value: identity.deviceKey),
                    MacEntry(id: "ed25519:\(identity.master)", value: identity.master),
                ])
            try await driver.send("m.key.verification.mac", to: alice.userID, device: alice.deviceID, content: mac)
            try await device.syncExpecting(flow, "awaiting secrets") { if case .awaitingSecrets = $0 { true } else { false } }
            var requests: [SecretAsk] = []
            for _ in 0..<4 {
                let content = try JSONDocument.parse(try await driver.await("m.secret.request").encoded()).root
                requests.append(SecretAsk(name: try content.decode(String.self, at: "name"), id: try content.decode(String.self, at: "request_id")))
            }
            let selfSigning = try #require(requests.first { $0.name == "m.cross_signing.self_signing" })

            // Act
            try await driver.secretSend(selfSigning.name, answering: selfSigning.id, to: alice.userID, device: alice.deviceID)
            let phase = try await device.syncExpecting(flow, "self-signature read back") { phase in
                if case .awaitingSecrets(let pending) = phase { pending.selfSignature == .confirmed } else { false }
            }
            let signatures = try await scenario.serverSignatures(of: alice.userID, device: alice.deviceID)
            let held = try await device.store.read { txn throws(StoreFailure) in try PrivateKeyStore.key(.selfSigning, in: txn) }

            // Assert
            await driver.nio.stop()
            #expect(requests.map(\.name).sorted() == ["m.cross_signing.master", "m.cross_signing.self_signing", "m.cross_signing.user_signing", "m.megolm_backup.v1"])
            guard case .awaitingSecrets(let pending) = phase else {
                Issue.record("the flow left awaitingSecrets: \(phase)")
                return
            }
            #expect(pending.received == [.crossSigningSelfSigning])
            #expect(signatures.contains("ed25519:\(identity.selfSigning)"))
            guard case .found(let key) = held else {
                Issue.record("the self-signing key was not stored")
                return
            }
            #expect(key.source == .secretShare)
            #expect(Base64.encode(key.publicKey) == identity.selfSigning)
        }
    }
}
