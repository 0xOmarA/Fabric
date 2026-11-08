import FabricCore
import FabricCrypto
import FabricE2EE
import FabricJSON
import FabricProtocol
import FabricStore
import FabricTestScratchTesting
import FabricTestServer
import FabricTestTime
import Foundation
import Testing

/// Self-verification of a new Fabric device by another device of the same user (C68, C70; EI 1.24) over the in-memory
/// to-device relay: the driver is device A, holding the cross-signing keys, with a vodozemac Olm account; Fabric is the
/// new device B. Level L2 for the SAS arithmetic and MACs (vodozemac computes the driver's side and checks Fabric's MAC)
/// and for Olm (vodozemac encrypts the secrets Fabric decrypts); the framework messages and the relay's key endpoints
/// are the test's reading of the spec (L3, weaker oracle). Time is the manual clock: the deadline passes when the test
/// moves it.
@Suite(.scratchDirectory)
struct SelfVerificationRelayTests {
    /// The driver verifies Fabric by SAS (codes equal on both sides, vodozemac accepts Fabric's MAC); Fabric asks for the
    /// three cross-signing keys and, since it has not read a backup version yet, the backup key without waiting for it
    /// (EI 1.24 step 2). The driver withholds the secrets: the owner's deadline timer, once the homeserver clock passes the deadline, ends the flow
    /// `verifiedWithoutSecrets` naming the three cross-signing keys, not verified. "Retry transfer" asks again with new
    /// request IDs and no new SAS; the driver answers over Olm; Fabric validates the self-signing key against the
    /// published one, signs itself, reads the signature back, and the flow ends verified, the relay listing the
    /// self-signing key's signature on Fabric's device and Fabric holding the key from the secret share.
    @Test func selfVerificationWithoutSecretsEndsTypedOverTheRelay() async throws {
        try await RelayScenario.with { scenario in
            // Arrange
            let run = try await Self.untilCodes(scenario)
            let holder = run.driver
            let fabricCodes = try await scenario.fabricCodes(run.flow)
            let driverCodes = try await run.driverCodes()
            let fabricMac = try await run.fabricConfirms()
            let fabricKey = try await scenario.device.deviceKey().base64
            let macAccepted = try await run.driverAccepts(fabricMac, expected: [MacEntry(id: "ed25519:ALICEDEV", value: fabricKey)])
            try await run.driverSendsMac(Self.honestKeys(holder, scenario))
            let firstRequests = try Self.secretRequests(to: holder)
            let awaiting = try await scenario.device.phase(run.flow)

            // Act
            let withoutSecrets = try await scenario.device.withDeadlines {
                await scenario.time.advance(by: .seconds(660))
                return try await scenario.device.phase(run.flow)
            }
            try await scenario.device.write { service, txn throws(StoreFailure) in try service.perform(.retrySecretTransfer, on: run.flow, in: &txn) }
            let retried = Array(try Self.secretRequests(to: holder).dropFirst(firstRequests.count))
            for request in retried {
                try await holder.sendSecret(
                    try Self.secret(named: request.name, of: scenario.identity), answering: request.id, to: scenario.alice, device: scenario.device.own.device)
            }
            try await scenario.device.sync()

            // Assert
            #expect(fabricCodes == driverCodes)
            #expect(macAccepted)
            guard case .awaitingSecrets = awaiting else {
                Issue.record("the flow did not wait for secrets after the MACs: \(String(describing: awaiting))")
                return
            }
            #expect(firstRequests.map(\.name).sorted() == Self.crossSigningNames + ["m.megolm_backup.v1"])
            #expect(withoutSecrets == .done(.verifiedWithoutSecrets(missing: [.crossSigningMaster, .crossSigningSelfSigning, .crossSigningUserSigning])))
            #expect(retried.map(\.name).sorted() == Self.crossSigningNames)
            #expect(Set(retried.map(\.id)).isDisjoint(with: firstRequests.map(\.id)))
            #expect(scenario.relay.outbox(type: "m.key.verification.start").count == 1)
            #expect(
                try await scenario.device.phase(run.flow)
                    == .done(.verified(VerifiedSubjects(user: scenario.alice, device: holder.device, masterKey: scenario.identity.master.publicKey))))
            #expect(try await scenario.listsSelfSigningSignature(on: scenario.device.own.device))
            let held = try await scenario.device.store.read { txn throws(StoreFailure) in try PrivateKeyStore.key(.selfSigning, in: txn) }
            guard case .found(let key) = held else {
                Issue.record("the self-signing key was not stored")
                return
            }
            #expect(key.source == .secretShare)
            #expect(key.publicKey == scenario.identity.selfSigning.publicKey.bytes)
        }
    }

    /// The driver verifies Fabric by SAS and answers only the request for the self-signing key: Fabric validates it,
    /// signs its own device and reads the signature back (the relay lists it), yet the flow keeps waiting for the master
    /// and user-signing keys instead of reporting verified; at the deadline it ends `verifiedWithoutSecrets` naming
    /// exactly those two, so the user is offered to retry the transfer (C68).
    @Test func selfVerificationWithOnlyTheSelfSigningKeyEndsWithoutTheOtherTwoOverTheRelay() async throws {
        try await RelayScenario.with { scenario in
            // Arrange
            let run = try await Self.untilCodes(scenario)
            let holder = run.driver
            _ = try await run.fabricConfirms()
            try await run.driverSendsMac(Self.honestKeys(holder, scenario))
            let requests = try Self.secretRequests(to: holder)
            let selfSigning = try #require(requests.first { $0.name == "m.cross_signing.self_signing" })

            // Act
            try await holder.sendSecret(
                TestIdentity.secret(of: scenario.identity.selfSigning), answering: selfSigning.id, to: scenario.alice, device: scenario.device.own.device)
            try await scenario.device.sync()
            let afterSignature = try await scenario.device.phase(run.flow)
            let ended = try await scenario.device.withDeadlines {
                await scenario.time.advance(by: .seconds(660))
                return try await scenario.device.phase(run.flow)
            }

            // Assert
            guard case .awaitingSecrets(let pending) = afterSignature else {
                Issue.record("the flow ended once the self-signature was read back: \(String(describing: afterSignature))")
                return
            }
            #expect(pending.received == [.crossSigningSelfSigning])
            #expect(pending.selfSignature == .confirmed)
            #expect(ended == .done(.verifiedWithoutSecrets(missing: [.crossSigningMaster, .crossSigningUserSigning])))
            #expect(try await scenario.listsSelfSigningSignature(on: scenario.device.own.device))
        }
    }

    /// The driver's MAC names a key outside the keys fixed at the start (another device ID, with a valid MAC and a valid
    /// key-ID list): Fabric cancels with `m.key_mismatch`, verifies nothing, asks for no secret and uploads no signature
    /// (C70).
    @Test func macNamingAKeyOutsideTheStartCancelsWithKeyMismatchOverTheRelay() async throws {
        try await RelayScenario.with { scenario in
            // Arrange
            let run = try await Self.untilCodes(scenario)
            let holder = run.driver
            _ = try await run.fabricConfirms()

            // Act
            try await run.driverSendsMac([
                MacEntry(id: "ed25519:\(holder.device.rawValue)", value: holder.deviceKey), MacEntry(id: "ed25519:INJECTEDDEVICE", value: holder.deviceKey),
            ])

            // Assert
            #expect(try await scenario.device.phase(run.flow) == .done(.cancelled(by: .local(.sasMacMismatch), code: .keyMismatch)))
            #expect(try holder.last("m.key.verification.cancel", flow: run.txn).field("code")?.textValue == "m.key_mismatch")
            #expect(holder.received("m.secret.request").isEmpty)
            #expect(scenario.relay.requests(to: "keys/signatures/upload").isEmpty)
        }
    }

    /// The driver MACs its device key ID with another key's value (correctly MACed and listed): the key differs from the
    /// one Fabric stored from `/keys/query`, so Fabric cancels with `m.key_mismatch`, asks for no secret and holds no
    /// self-signing key (C70).
    @Test func macOverAKeyOtherThanThePublishedOneCancelsWithKeyMismatchOverTheRelay() async throws {
        try await RelayScenario.with { scenario in
            // Arrange
            let run = try await Self.untilCodes(scenario)
            let holder = run.driver
            _ = try await run.fabricConfirms()

            // Act
            try await run.driverSendsMac([MacEntry(id: "ed25519:\(holder.device.rawValue)", value: scenario.identity.selfSigning.publicKey.base64)])

            // Assert
            #expect(try await scenario.device.phase(run.flow) == .done(.cancelled(by: .local(.sasMacMismatch), code: .keyMismatch)))
            #expect(try holder.last("m.key.verification.cancel", flow: run.txn).field("code")?.textValue == "m.key_mismatch")
            #expect(holder.received("m.secret.request").isEmpty)
            let held = try await scenario.device.store.read { txn throws(StoreFailure) in try PrivateKeyStore.key(.selfSigning, in: txn) }
            guard case .confirmedAbsent = held else {
                Issue.record("a secret was stored after a key mismatch")
                return
            }
        }
    }

    /// The names of the three cross-signing secrets, sorted.
    private static let crossSigningNames = ["m.cross_signing.master", "m.cross_signing.self_signing", "m.cross_signing.user_signing"]

    /// The identity published, the holder signed by it, Fabric tracking alice, and a SAS Fabric started with the holder
    /// up to the codes.
    private static func untilCodes(_ scenario: RelayScenario) async throws -> RelaySas {
        try scenario.publishIdentity()
        let holder = try await scenario.driver("DRIVERDEV")
        try await holder.publish(signedBy: scenario.identity.selfSigning)
        try await scenario.device.track([scenario.alice])
        return try await RelaySas.fabricStarts(scenario, with: holder)
    }

    /// The honest MAC keys of the holder: its device key and the identity's master key.
    private static func honestKeys(_ holder: RelayDriver, _ scenario: RelayScenario) -> [MacEntry] {
        let master = scenario.identity.master.publicKey.base64
        return [MacEntry(id: "ed25519:\(holder.device.rawValue)", value: holder.deviceKey), MacEntry(id: "ed25519:\(master)", value: master)]
    }

    /// The secret requests Fabric sent to `holder`, in order.
    private static func secretRequests(to holder: RelayDriver) throws -> [SecretAsk] {
        try holder.received("m.secret.request").map { message throws -> SecretAsk in
            guard let name = message.content.field("name")?.textValue, let id = message.content.field("request_id")?.textValue else {
                throw DriverExpectation.missing("a secret request's name and ID")
            }
            return SecretAsk(name: name, id: id)
        }
    }

    /// The secret of `identity` called `name`.
    private static func secret(named name: String, of identity: TestIdentity) throws -> String {
        switch name {
        case "m.cross_signing.master": return TestIdentity.secret(of: identity.master)
        case "m.cross_signing.self_signing": return TestIdentity.secret(of: identity.selfSigning)
        case "m.cross_signing.user_signing": return TestIdentity.secret(of: identity.userSigning)
        default: throw DriverExpectation.missing("a secret called \(name)")
        }
    }
}

/// One secret request Fabric sent.
struct SecretAsk: Sendable, Equatable {
    /// The secret's name.
    let name: String
    /// The request ID.
    let id: String
}
