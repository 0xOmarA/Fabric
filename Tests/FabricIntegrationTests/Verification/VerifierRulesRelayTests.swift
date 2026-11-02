import FabricCore
import FabricCrypto
import FabricE2EE
import FabricJSON
import FabricStore
import FabricTestScratchTesting
import FabricTestServer
import FabricTestTime
import Foundation
import Testing

/// Who may verify and who may receive secrets among a user's own devices (C70; EI 1.24, element-web#25720), over the
/// in-memory to-device relay: relay drivers play the other own devices, their keys published by the test. Level L3 for
/// the framework messages and the key endpoints (weaker oracle: the test's reading of the spec), L2 for Olm (vodozemac
/// decrypts the secret, or no Olm message is sent at all). Every absence is an exact count of what Fabric sent after it
/// settled.
@Suite(.scratchDirectory)
struct VerifierRulesRelayTests {
    /// The user's identity exists but neither Fabric's device nor the driver's device is cross-signed or holds the
    /// self-signing key: Fabric refuses to start self-verification (no verifier), ignores the driver's request without
    /// a prompt or an answer, and once the driver's device is signed and the device list says so, the same kind of
    /// request becomes a prompt naming that device.
    @Test func freshUnverifiedOwnDevicesCannotVerifyEachOtherOverTheRelay() async throws {
        try await RelayScenario.with { scenario in
            // Arrange
            try scenario.publishIdentity()
            let driver = try await scenario.driver("DRIVERDEV")
            try await driver.publish(signedBy: nil)
            try await scenario.device.track([scenario.alice])

            // Act
            let started = try await scenario.device.write { service, txn throws(StoreFailure) in try service.start(.ownDevices, in: &txn) }
            driver.send("m.key.verification.request", content: scenario.request("fresh-unsigned", from: driver))
            try await scenario.device.sync()
            let promptsWhileUnsigned = try await scenario.device.requestedFlows()
            let flowsWhileUnsigned = try await scenario.device.flows()
            let sentWhileUnsigned = Self.verificationMessages(scenario)
            try await driver.publish(signedBy: scenario.identity.selfSigning)
            scenario.relay.markChanged(scenario.alice)
            try await scenario.device.sync()
            driver.send("m.key.verification.request", content: scenario.request("fresh-signed", from: driver))
            try await scenario.device.sync()
            let promptsOnceSigned = try await scenario.device.requestedFlows()

            // Assert
            #expect(started == .refused(.noVerifierAvailable))
            #expect(promptsWhileUnsigned.isEmpty)
            #expect(flowsWhileUnsigned.isEmpty)
            #expect(sentWhileUnsigned.isEmpty)
            #expect(promptsOnceSigned.map(\.id.rawValue) == ["fresh-signed"])
            #expect(promptsOnceSigned.first?.requester == .ownDevice(driver.device))
        }
    }

    /// Fabric's device is verified (the identity signed it, and Fabric holds the master key's private part) but does not
    /// hold the self-signing key, so it is no verifier (C70, element-meta#2642): self-verification asks only the holder,
    /// never the new unsigned device, and the new device's request is ignored without a prompt or an answer.
    @Test func verifiedOwnDeviceWithoutTheSelfSigningKeyIsNoVerifierOverTheRelay() async throws {
        try await RelayScenario.with { scenario in
            // Arrange
            try scenario.publishIdentity()
            let holder = try await scenario.driver("HOLDERDEV")
            try await holder.publish(signedBy: scenario.identity.selfSigning)
            try await scenario.device.plantPrivateKeys([PlantedKey(usage: .master, key: scenario.identity.master)])
            try scenario.signFabricsDevice()
            let newcomer = try await scenario.driver("NEWCOMERDEV")
            try await newcomer.publish(signedBy: nil)
            try await scenario.device.track([scenario.alice])
            let own = scenario.device.own
            let standing = try await scenario.device.store.read { txn throws(StoreFailure) in
                try TrustGraph.ownIdentity(of: own, secretStorage: .loaded(.notConfigured), in: txn)
            }

            // Act
            let started = try await scenario.device.write { service, txn throws(StoreFailure) in try service.start(.ownDevices, in: &txn) }
            let requests = scenario.relay.outbox(type: "m.key.verification.request")
            newcomer.send("m.key.verification.request", content: scenario.request("from-newcomer", from: newcomer))
            try await scenario.device.sync()
            let prompts = try await scenario.device.requestedFlows()
            let toNewcomer = Self.verificationMessages(scenario).filter { $0.device == newcomer.device.rawValue }

            // Assert
            #expect(standing == .verified)
            guard case .started(let flow) = started else {
                Issue.record("self-verification did not start: \(started)")
                return
            }
            #expect(requests.map(\.device) == [holder.device.rawValue])
            #expect(requests.map(\.transaction) == [flow.rawValue])
            #expect(requests.first?.content.field("from_device")?.textValue == own.device.rawValue)
            #expect(prompts.isEmpty)
            #expect(toNewcomer.isEmpty)
        }
    }

    /// PN-S49's own-device request with no encrypted room anywhere and nothing tracked by the test: Fabric's device has
    /// synced once when a second device of alice appears, signed by the identity; the next batch names alice in
    /// `device_lists.changed`, Fabric queries her list on its own (exactly one query, naming her), and the second
    /// device's request then becomes a prompt naming that device.
    @Test func ownCrossSignedDeviceRequestPromptsAfterTheDeviceListChangeOverTheRelay() async throws {
        try await RelayScenario.with { scenario in
            // Arrange
            try scenario.publishIdentity()
            let second = try await scenario.driver("SECONDDEV")
            try await second.publish(signedBy: scenario.identity.selfSigning)
            let queriesBefore = scenario.relay.requests(to: "keys/query").count
            scenario.relay.markChanged(scenario.alice)
            try await scenario.device.sync()
            let queries = Array(scenario.relay.requests(to: "keys/query").dropFirst(queriesBefore))
            let alice = scenario.alice
            let stored = try await scenario.device.store.read { txn throws(StoreFailure) in
                guard case .interned(let nid) = try txn.lookup(alice) else { return false }
                return try DeviceStore.devices(of: nid, in: txn).contains { $0.id == second.device }
            }

            // Act
            second.send("m.key.verification.request", content: scenario.request("own-plain", from: second))
            try await scenario.device.sync()
            let prompts = try await scenario.device.requestedFlows()

            // Assert
            #expect(stored)
            #expect(queries.map { ($0.body?.field("device_keys")?.objectMembers ?? []).map(\.key.rawValue) } == [[alice.rawValue]])
            #expect(prompts.map(\.id.rawValue) == ["own-plain"])
            #expect(prompts.first?.requester == .ownDevice(second.device))
        }
    }

    /// Fabric holds the self-signing key. An own device not cross-signed by it asks for the key and gets nothing; the
    /// cross-signed device asks the same and receives, over Olm, the very seed of the published key, in the one Olm
    /// message Fabric sends.
    @Test func secretAskedByAnUncrossSignedOwnDeviceIsRefusedAndTheSignedOneGetsTheSeed() async throws {
        try await RelayScenario.with { scenario in
            // Arrange
            let holder = try await scenario.driver("HOLDERDEV", oneTimeKeys: 1)
            try await scenario.fabricAsVerifier(holder: holder)
            let stranger = try await scenario.driver("STRANGERDEV", oneTimeKeys: 1)
            try await stranger.publish(signedBy: nil)
            try await scenario.device.track([scenario.alice])
            let name = "m.cross_signing.self_signing"

            // Act
            stranger.send("m.secret.request", content: Self.secretRequest(name, id: "refused-request", from: stranger))
            holder.send("m.secret.request", content: Self.secretRequest(name, id: "answered-request", from: holder))
            try await scenario.device.sync()
            try await scenario.device.answerSecretRequests()
            let toHolder = try await holder.decryptedPayloads()
            let counts = try await scenario.device.store.read { txn throws(StoreFailure) in
                [try IncomingRequestStore.count(in: .refused, in: txn), try IncomingRequestStore.count(in: .answered, in: txn)]
            }

            // Assert
            #expect(scenario.relay.outbox(type: "m.room.encrypted").map(\.device) == [holder.device.rawValue])
            #expect(stranger.received("m.room.encrypted").isEmpty)
            #expect(toHolder.map { $0.field("type")?.textValue } == ["m.secret.send"])
            #expect(toHolder.first?.field("content")?.field("request_id")?.textValue == "answered-request")
            #expect(toHolder.first?.field("content")?.field("secret")?.textValue == TestIdentity.secret(of: scenario.identity.selfSigning))
            #expect(counts == [1, 1])
        }
    }

    /// A plaintext `m.secret.request` for `name` with request ID `id` from `asker`.
    private static func secretRequest(_ name: String, id: String, from asker: RelayDriver) -> JSONValue {
        ["action": "request", "name": .string(name), "requesting_device_id": .string(asker.device.rawValue), "request_id": .string(id)]
    }

    /// Every verification message Fabric sent.
    private static func verificationMessages(_ scenario: RelayScenario) -> [RelayedMessage] {
        scenario.relay.outbox.filter { $0.type.hasPrefix("m.key.verification.") }
    }
}
