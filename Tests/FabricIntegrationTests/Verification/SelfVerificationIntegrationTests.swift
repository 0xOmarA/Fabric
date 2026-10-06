import FabricCore
import FabricCrypto
import FabricE2EE
import FabricJSON
import FabricProtocol
import FabricStore
import FabricTestDoubles
import FabricTestHarness
import FabricTestScratchTesting
import Foundation
import Testing

/// Self-verification of a new Fabric device by another device of the same user (C68, C70; EI 1.24): the
/// vodozemac SAS driver (EI 4.4) is device A, holding the cross-signing keys; Fabric is the new device B. Level
/// L2 for the SAS arithmetic and MACs (vodozemac checks Fabric's MAC, Fabric checks vodozemac's), L1 for Olm
/// (nio carries the secrets) and for the signature (tuwunel verifies it on upload); the framework messages are
/// the driver's reading of the spec (L3, weaker oracle).
@Suite(.scratchDirectory)
struct SelfVerificationIntegrationTests {
    /// The driver verifies Fabric by SAS (codes equal on both sides, vodozemac accepts Fabric's MAC) and then
    /// withholds the secrets: the owner's deadline timer, once the homeserver clock passes the deadline, ends the
    /// flow `verifiedWithoutSecrets` naming the three cross-signing keys, not verified. "Retry transfer" asks again without a new SAS; the driver answers over Olm; Fabric
    /// validates the self-signing key against the published one, signs itself, reads the signature back, and the
    /// flow ends verified, with the server listing the self-signing key's signature on Fabric's device.
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(4)))
    func selfVerificationWithoutSecretsEndsTypedThenSucceeds() async throws {
        try await VerificationScenario.with { scenario in
            // Arrange
            let driver = try await scenario.driver(try await scenario.anotherDevice(of: scenario.alice))
            let identity = try await driver.identity()
            let run = try await DriverSasRun.untilCodes(scenario, driver: driver)
            let fabricCodes = try await run.fabricCodes()
            let driverCodes = try await run.driverCodes()
            let fabricMac = try await run.fabricConfirms()
            let fabricKey = try await scenario.device.deviceKey().base64
            let macAccepted = try await driver.sasCheckMac(
                run.txn, sender: run.fabricParty, receiver: run.driverParty, mac: fabricMac,
                expected: [MacEntry(id: "ed25519:\(scenario.alice.deviceID.rawValue)", value: fabricKey)])
            try await run.driverSendsMac([
                MacEntry(id: "ed25519:\(driver.account.deviceID.rawValue)", value: identity.deviceKey),
                MacEntry(id: "ed25519:\(identity.master)", value: identity.master),
            ])
            try await scenario.device.waitForPhase(run.flow, "awaiting secrets") { if case .awaitingSecrets = $0 { true } else { false } }
            let firstRequests = try await Self.requests(from: driver, count: 3)

            // Act
            let withoutSecrets = try await scenario.device.withDeadlines {
                scenario.device.continuous.advance(by: .seconds(660))
                try await scenario.device.waitForPhase(run.flow, "verified without secrets") { if case .done = $0 { true } else { false } }
                return try await scenario.device.flow(run.flow)?.phase
            }
            try await scenario.device.write { service, txn throws(StoreFailure) in try service.perform(.retrySecretTransfer, on: run.flow, in: &txn) }
            try await scenario.device.settle()
            let retried = try await Self.requests(from: driver, count: 3)
            for request in retried {
                try await driver.secretSend(request.name, answering: request.id, to: scenario.alice.userID, device: scenario.alice.deviceID)
            }
            try await scenario.device.waitForPhase(run.flow, "verified") { if case .done = $0 { true } else { false } }

            // Assert
            await driver.nio.stop()
            #expect(fabricCodes == driverCodes)
            #expect(macAccepted)
            #expect(Set(firstRequests.map(\.name)) == ["m.cross_signing.master", "m.cross_signing.self_signing", "m.cross_signing.user_signing"])
            #expect(withoutSecrets == .done(.verifiedWithoutSecrets(missing: [.crossSigningMaster, .crossSigningSelfSigning, .crossSigningUserSigning])))
            #expect(Set(retried.map(\.id)).isDisjoint(with: firstRequests.map(\.id)))
            let master = try Ed25519PublicKey(base64: identity.master)
            #expect(
                try await scenario.device.flow(run.flow)?.phase
                    == .done(.verified(VerifiedSubjects(user: scenario.alice.userID, device: driver.account.deviceID, masterKey: master))))
            #expect(try await scenario.serverSignatures(of: scenario.alice.userID, device: scenario.alice.deviceID).contains("ed25519:\(identity.selfSigning)"))
            let held = try await scenario.device.store.read { txn throws(StoreFailure) in try PrivateKeyStore.key(.selfSigning, in: txn) }
            guard case .found(let key) = held else {
                Issue.record("the self-signing key was not stored")
                return
            }
            #expect(key.source == .secretShare)
            #expect(Base64.encode(key.publicKey) == identity.selfSigning)
        }
    }

    /// The driver verifies Fabric by SAS and answers only the request for the self-signing key: Fabric validates
    /// it, signs its own device and reads the signature back (the server lists it), yet the flow keeps waiting
    /// for the master and user-signing keys instead of reporting verified; at the deadline it ends
    /// `verifiedWithoutSecrets` naming exactly those two, so the user is offered to retry the transfer (C68).
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(4)))
    func selfVerificationWithOnlySelfSigningKeyEndsWithoutSecretsNamingTheRest() async throws {
        try await VerificationScenario.with { scenario in
            // Arrange
            let driver = try await scenario.driver(try await scenario.anotherDevice(of: scenario.alice))
            let identity = try await driver.identity()
            let run = try await DriverSasRun.untilCodes(scenario, driver: driver)
            _ = try await run.fabricConfirms()
            try await run.driverSendsMac([
                MacEntry(id: "ed25519:\(driver.account.deviceID.rawValue)", value: identity.deviceKey),
                MacEntry(id: "ed25519:\(identity.master)", value: identity.master),
            ])
            try await scenario.device.waitForPhase(run.flow, "awaiting secrets") { if case .awaitingSecrets = $0 { true } else { false } }
            let requests = try await Self.requests(from: driver, count: 3)
            let selfSigning = try #require(requests.first { $0.name == "m.cross_signing.self_signing" })

            // Act
            try await driver.secretSend(selfSigning.name, answering: selfSigning.id, to: scenario.alice.userID, device: scenario.alice.deviceID)
            try await scenario.device.waitForPhase(run.flow, "self-signature read back") { phase in
                guard case .awaitingSecrets(let pending) = phase else {
                    return phase.isOpen == false
                }
                return pending.selfSignature == .confirmed
            }
            let afterSignature = try await scenario.device.flow(run.flow)?.phase
            let ended = try await scenario.device.withDeadlines {
                scenario.device.continuous.advance(by: .seconds(660))
                try await scenario.device.waitForPhase(run.flow, "verified without secrets") { if case .done(.verifiedWithoutSecrets) = $0 { true } else { false } }
                return try await scenario.device.flow(run.flow)?.phase
            }

            // Assert
            await driver.nio.stop()
            guard case .awaitingSecrets(let pending) = afterSignature else {
                Issue.record("the flow ended once the self-signature was read back: \(String(describing: afterSignature))")
                return
            }
            #expect(pending.received == [.crossSigningSelfSigning])
            #expect(ended == .done(.verifiedWithoutSecrets(missing: [.crossSigningMaster, .crossSigningUserSigning])))
            #expect(try await scenario.serverSignatures(of: scenario.alice.userID, device: scenario.alice.deviceID).contains("ed25519:\(identity.selfSigning)"))
        }
    }

    /// The driver's MAC names a key outside the keys fixed at the start (another device ID, with a valid MAC
    /// and a valid key-ID list): Fabric cancels with `m.key_mismatch`, verifies nothing and asks for no secret
    /// (C70).
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(3)))
    func sasWithMismatchedKeyIdCancelsKeyMismatch() async throws {
        try await VerificationScenario.with { scenario in
            // Arrange
            let driver = try await scenario.driver(try await scenario.anotherDevice(of: scenario.alice))
            let identity = try await driver.identity()
            let run = try await DriverSasRun.untilCodes(scenario, driver: driver)
            _ = try await run.fabricConfirms()

            // Act
            try await run.driverSendsMac([
                MacEntry(id: "ed25519:\(driver.account.deviceID.rawValue)", value: identity.deviceKey),
                MacEntry(id: "ed25519:INJECTEDDEVICE", value: identity.deviceKey),
            ])
            try await scenario.device.waitForPhase(run.flow, "cancelled") { if case .done = $0 { true } else { false } }
            try await scenario.device.settle()
            let cancel = try await driver.await("m.key.verification.cancel", flow: run.txn)
            let leftover = try await driver.drain()

            // Assert
            await driver.nio.stop()
            #expect(try await scenario.device.flow(run.flow)?.phase == .done(.cancelled(by: .local, code: .keyMismatch)))
            #expect(try JSONDocument.parse(cancel.encoded()).root.decode(String.self, at: "code") == "m.key_mismatch")
            #expect(!leftover.contains("m.secret.request"))
            #expect(!(try await scenario.serverSignatures(of: scenario.alice.userID, device: driver.account.deviceID).contains("ed25519:\(scenario.alice.deviceID.rawValue)")))
        }
    }

    /// The driver MACs its device key ID with another key's value (correctly MACed and listed): the key differs
    /// from the one Fabric stored from `/keys/query`, so Fabric cancels with `m.key_mismatch` (C70).
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(3)))
    func sasWithKeyDifferentFromPublishedCancels() async throws {
        try await VerificationScenario.with { scenario in
            // Arrange
            let driver = try await scenario.driver(try await scenario.anotherDevice(of: scenario.alice))
            let identity = try await driver.identity()
            let run = try await DriverSasRun.untilCodes(scenario, driver: driver)
            _ = try await run.fabricConfirms()

            // Act
            try await run.driverSendsMac([MacEntry(id: "ed25519:\(driver.account.deviceID.rawValue)", value: identity.selfSigning)])
            try await scenario.device.waitForPhase(run.flow, "cancelled") { if case .done = $0 { true } else { false } }
            try await scenario.device.settle()
            let cancel = try await driver.await("m.key.verification.cancel", flow: run.txn)

            // Assert
            await driver.nio.stop()
            #expect(try await scenario.device.flow(run.flow)?.phase == .done(.cancelled(by: .local, code: .keyMismatch)))
            #expect(try JSONDocument.parse(cancel.encoded()).root.decode(String.self, at: "code") == "m.key_mismatch")
            let held = try await scenario.device.store.read { txn throws(StoreFailure) in try PrivateKeyStore.key(.selfSigning, in: txn) }
            guard case .confirmedAbsent = held else {
                Issue.record("a secret was stored after a key mismatch")
                return
            }
        }
    }

    /// Waits for `count` secret requests at the driver; their names and request IDs.
    private static func requests(from driver: VerifyDriver, count: Int) async throws -> [SecretAsk] {
        var asks: [SecretAsk] = []
        for _ in 0..<count {
            let content = try JSONDocument.parse(try await driver.await("m.secret.request").encoded()).root
            asks.append(SecretAsk(name: try content.decode(String.self, at: "name"), id: try content.decode(String.self, at: "request_id")))
        }
        return asks
    }
}

/// One secret request the driver received.
struct SecretAsk: Sendable, Equatable {
    /// The secret's name.
    let name: String
    /// The request ID.
    let id: String
}
