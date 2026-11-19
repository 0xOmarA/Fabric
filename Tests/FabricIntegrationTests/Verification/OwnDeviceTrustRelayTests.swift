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

/// Which own devices this Mac sends its secrets to when the server is hostile (C64, EI 1.22 to 1.24): the relay plays a
/// server that swaps the cross-signing keys it publishes for alice at each point of an answer, and relay drivers play
/// alice's other devices, real or planted. A device counts only through a master key this Mac holds or verified itself;
/// a master key the server changed is shown as an identity change and stops every answer; and an answer queued while the
/// device was trusted is encrypted only if it still is when it is frozen. Level L3 for the key endpoints (the test's
/// reading of the spec), L2 for Olm (vodozemac decrypts what Fabric sends). Every absence is an exact count of what
/// Fabric sent after it settled.
@Suite(.scratchDirectory)
struct OwnDeviceTrustRelayTests {
    /// The secret every test asks for.
    static let selfSigning = "m.cross_signing.self_signing"

    /// The server publishes a master and self-signing key of its own for alice and a device signed by them. The planted
    /// device asks for the self-signing and master keys and the real other device asks too: Fabric answers none of them,
    /// sends no Olm message at all, and shows the identity change.
    @Test func aDevicePlantedUnderKeysTheServerSwappedGetsNoSecretAndTheChangeIsShown() async throws {
        try await RelayScenario.with { scenario in
            // Arrange
            let holder = try await scenario.driver("HOLDERDEV", oneTimeKeys: 1)
            try await scenario.fabricAsVerifier(holder: holder)
            let planted = try await scenario.driver("PLANTEDDEV", oneTimeKeys: 2)
            let servers = try TestIdentity(user: scenario.alice)
            try scenario.relay.publish(servers)
            try await planted.publish(signedBy: servers.selfSigning)
            scenario.relay.markChanged(scenario.alice)
            try await scenario.device.sync()

            // Act
            planted.send("m.secret.request", content: Self.secretRequest(Self.selfSigning, id: "planted-ssk", from: planted))
            planted.send("m.secret.request", content: Self.secretRequest("m.cross_signing.master", id: "planted-msk", from: planted))
            holder.send("m.secret.request", content: Self.secretRequest(Self.selfSigning, id: "holder-ssk", from: holder))
            try await scenario.device.sync()
            try await scenario.device.answerSecretRequests()
            let counts = try await Self.counts(scenario)
            let own = scenario.device.own
            let identity = try await scenario.device.store.read { txn throws(StoreFailure) in
                try TrustGraph.ownIdentity(of: own, secretStorage: .loaded(.notConfigured), in: txn)
            }

            // Assert
            #expect(scenario.relay.outbox(type: "m.room.encrypted").isEmpty)
            #expect(counts == RequestCounts(answered: 0, refused: 3))
            guard case .identityChanged(let change) = identity else {
                Issue.record("the swapped identity is not shown as a change: \(identity)")
                return
            }
            #expect(change.previous == scenario.identity.master.publicKey)
            #expect(change.current == servers.master.publicKey)
        }
    }

    /// Fabric was verified by SAS (its pin on alice's master key is `verified`) and holds the self-signing key, not the
    /// master key. The server then publishes a master key of its own that signs alice's real self-signing key. The real
    /// other device, still signed by that self-signing key, got the secret before the change and gets nothing after:
    /// holding the self-signing key is no evidence for the master key that signs it.
    @Test func aMasterKeyTheServerSwappedOverThisMacsSelfSigningKeyStopsEverySecret() async throws {
        try await RelayScenario.with { scenario in
            // Arrange
            let alice = scenario.alice
            let identity = scenario.identity
            let holder = try await scenario.driver("HOLDERDEV", oneTimeKeys: 2)
            try scenario.publishIdentity()
            try await scenario.device.plantPrivateKeys([
                PlantedKey(usage: .selfSigning, key: identity.selfSigning), PlantedKey(usage: .userSigning, key: identity.userSigning),
            ])
            try scenario.signFabricsDevice()
            try await holder.publish(signedBy: identity.selfSigning)
            try await scenario.device.track([alice])
            let master = identity.master.publicKey
            try await scenario.device.store.write { txn throws(StoreFailure) in _ = try IdentityPins.markVerified(alice, master: master, in: &txn) }
            holder.send("m.secret.request", content: Self.secretRequest(Self.selfSigning, id: "before-swap", from: holder))
            try await scenario.device.sync()
            try await scenario.device.answerSecretRequests()
            let before = try await holder.decryptedPayloads()

            // Act
            let swapped = TestIdentity(
                user: alice, master: try Ed25519PrivateKey.generate(), selfSigning: identity.selfSigning, userSigning: identity.userSigning)
            try scenario.relay.publish(swapped)
            scenario.relay.markChanged(alice)
            try await scenario.device.sync()
            holder.send("m.secret.request", content: Self.secretRequest(Self.selfSigning, id: "after-swap", from: holder))
            try await scenario.device.sync()
            try await scenario.device.answerSecretRequests()
            let messages = holder.received("m.room.encrypted").count
            let counts = try await Self.counts(scenario)

            // Assert
            #expect(before.map { $0.field("content")?.field("request_id")?.textValue } == ["before-swap"])
            #expect(messages == 1)
            #expect(counts == RequestCounts(answered: 1, refused: 1))
        }
    }

    /// The answer to a trusted device waits for the device's one-time key, which the server holds back once. Without a
    /// change in between, the key arrives on the claim's retry and the secret goes out: the control for the next test.
    @Test func anAnswerWaitingForItsClaimGoesOutToADeviceStillTrusted() async throws {
        try await RelayScenario.with { scenario in
            // Arrange
            let holder = try await scenario.driver("HOLDERDEV", oneTimeKeys: 1)
            try await scenario.fabricAsVerifier(holder: holder)
            scenario.relay.failClaims(1)
            holder.send("m.secret.request", content: Self.secretRequest(Self.selfSigning, id: "held", from: holder))
            try await scenario.device.sync()
            try await scenario.device.answerSecretRequests()
            let sentWhileHeld = scenario.relay.outbox(type: "m.room.encrypted").count

            // Act
            await scenario.time.advance(by: .seconds(600))
            try await scenario.device.settle()
            let received = try await holder.decryptedPayloads()

            // Assert
            #expect(sentWhileHeld == 0)
            #expect(scenario.relay.requests(to: "keys/claim").count == 2)
            #expect(received.map { $0.field("content")?.field("request_id")?.textValue } == ["held"])
        }
    }

    /// The same answer, queued while the device was trusted, waits for its claim; meanwhile the server publishes a master
    /// key of its own over alice's self-signing key. The claim in flight reserves the answer without counting it as sent.
    /// When the claim succeeds the answer is checked again in the transaction that would encrypt it, and nothing goes
    /// out or counts as answered.
    @Test func trustLostWhileTheAnswerWaitsForItsClaimSendsNothing() async throws {
        try await RelayScenario.with { scenario in
            // Arrange
            let alice = scenario.alice
            let identity = scenario.identity
            let holder = try await scenario.driver("HOLDERDEV", oneTimeKeys: 1)
            try await scenario.fabricAsVerifier(holder: holder)
            scenario.relay.failClaims(1)
            holder.send("m.secret.request", content: Self.secretRequest(Self.selfSigning, id: "held", from: holder))
            try await scenario.device.sync()
            try await scenario.device.answerSecretRequests()
            let waitingForClaim = try await Self.counts(scenario)

            // Act
            let swapped = TestIdentity(
                user: alice, master: try Ed25519PrivateKey.generate(), selfSigning: identity.selfSigning, userSigning: identity.userSigning)
            try scenario.relay.publish(swapped)
            scenario.relay.markChanged(alice)
            try await scenario.device.sync()
            await scenario.time.advance(by: .seconds(600))
            try await scenario.device.settle()
            let after = try await Self.counts(scenario)

            // Assert
            #expect(waitingForClaim == RequestCounts(answered: 0, refused: 0, answering: 1))
            #expect(after.answered == 0)
            #expect(scenario.relay.requests(to: "keys/claim").count == 2)
            #expect(scenario.relay.outbox(type: "m.room.encrypted").isEmpty)
        }
    }

    /// The first `PUT /sendToDevice` fails, so the answer stays pending. The trusted device gets it once on a retry
    /// of that transaction. Repeating the request during backoff or after delivery creates no extra send or count.
    @Test func anAnswerWhoseSendFailedOnceGoesOutOnTheRetry() async throws {
        try await RelayScenario.with { scenario in
            // Arrange
            let holder = try await Self.answerHeldAtTheSend(scenario)
            let repeated = Self.secretRequest(Self.selfSigning, id: "held", from: holder)

            // Act
            holder.send("m.secret.request", content: repeated)
            try await scenario.device.sync()
            try await scenario.device.answerSecretRequests()
            let waitingForRetry = try await Self.counts(scenario)
            let beforeRetry = Self.sendPaths(scenario)
            await scenario.time.advance(by: .seconds(600))
            try await scenario.device.settle()
            let afterRetry = try await Self.counts(scenario)
            holder.send("m.secret.request", content: repeated)
            try await scenario.device.sync()
            try await scenario.device.answerSecretRequests()
            let afterRepeat = try await Self.counts(scenario)
            let attempts = Self.sendPaths(scenario)
            let received = try await holder.decryptedPayloads()

            // Assert
            #expect(waitingForRetry == RequestCounts(answered: 0, refused: 0, answering: 1))
            #expect(beforeRetry.count == 1)
            #expect(afterRetry == RequestCounts(answered: 1, refused: 0))
            #expect(afterRepeat == afterRetry)
            #expect(attempts.count == 2)
            #expect(Set(attempts).count == 1)
            #expect(received.map { $0.field("content")?.field("request_id")?.textValue } == ["held"])
        }
    }

    /// The same failed send; meanwhile the server publishes a master key of its own over alice's self-signing key. The
    /// retry checks the device again. The pending answer never leaves or counts as answered.
    @Test func aDeviceNoLongerTrustedWhileTheSendIsHeldGetsNothing() async throws {
        try await RelayScenario.with { scenario in
            // Arrange
            let alice = scenario.alice
            let identity = scenario.identity
            let holder = try await Self.answerHeldAtTheSend(scenario)

            // Act
            try scenario.relay.publish(
                TestIdentity(user: alice, master: try Ed25519PrivateKey.generate(), selfSigning: identity.selfSigning, userSigning: identity.userSigning))
            scenario.relay.markChanged(alice)
            try await scenario.device.sync()
            await scenario.time.advance(by: .seconds(600))
            try await scenario.device.settle()
            let after = try await Self.counts(scenario)

            // Assert
            #expect(after.answered == 0)
            #expect(Self.sendPaths(scenario).count == 1)
            #expect(holder.received("m.room.encrypted").isEmpty)
        }
    }

    /// The same failed send; meanwhile the person resets the identity on this Mac to cut the device off: the new keys
    /// are published, this Mac holds them and pins the new master key as verified, and the new self-signing key does not
    /// sign the device. The pending answer never leaves or counts as answered.
    @Test func anIdentityResetWhileTheSendIsHeldCutsTheDeviceOff() async throws {
        try await RelayScenario.with { scenario in
            // Arrange
            let alice = scenario.alice
            let holder = try await Self.answerHeldAtTheSend(scenario)

            // Act
            let reset = try TestIdentity(user: alice)
            try scenario.relay.publish(reset)
            try await scenario.device.plantPrivateKeys([
                PlantedKey(usage: .master, key: reset.master), PlantedKey(usage: .selfSigning, key: reset.selfSigning),
                PlantedKey(usage: .userSigning, key: reset.userSigning),
            ])
            scenario.relay.markChanged(alice)
            try await scenario.device.sync()
            let master = reset.master.publicKey
            let trusted = try await scenario.device.store.write { txn throws(StoreFailure) in
                try IdentityPins.markVerified(alice, master: master, in: &txn)
            }
            await scenario.time.advance(by: .seconds(600))
            try await scenario.device.settle()
            let after = try await Self.counts(scenario)

            // Assert
            #expect(trusted == .written)
            #expect(after.answered == 0)
            #expect(Self.sendPaths(scenario).count == 1)
            #expect(holder.received("m.room.encrypted").isEmpty)
        }
    }

    /// The same failed send; meanwhile the device signs out and the server stops listing it. The pending answer
    /// never leaves or counts as answered.
    @Test func aDeviceSignedOutWhileTheSendIsHeldGetsNothing() async throws {
        try await RelayScenario.with { scenario in
            // Arrange
            let alice = scenario.alice
            let holder = try await Self.answerHeldAtTheSend(scenario)

            // Act
            scenario.relay.unpublish(device: holder.device, of: alice)
            scenario.relay.markChanged(alice)
            try await scenario.device.sync()
            await scenario.time.advance(by: .seconds(600))
            try await scenario.device.settle()
            let after = try await Self.counts(scenario)

            // Assert
            #expect(after.answered == 0)
            #expect(Self.sendPaths(scenario).count == 1)
            #expect(holder.received("m.room.encrypted").isEmpty)
        }
    }

    /// A trusted device asks for the self-signing key. The first `PUT /sendToDevice` fails. The frozen request waits
    /// on its backoff in the answering state, so another answer cannot start while this one is still pending.
    private static func answerHeldAtTheSend(_ scenario: RelayScenario) async throws -> RelayDriver {
        let holder = try await scenario.driver("HOLDERDEV", oneTimeKeys: 1)
        try await scenario.fabricAsVerifier(holder: holder)
        scenario.relay.failToDevice(1)
        holder.send("m.secret.request", content: secretRequest(selfSigning, id: "held", from: holder))
        try await scenario.device.sync()
        try await scenario.device.answerSecretRequests()
        guard sendPaths(scenario).count == 1, scenario.relay.outbox(type: "m.room.encrypted").isEmpty,
            try await counts(scenario) == RequestCounts(answered: 0, refused: 0, answering: 1)
        else {
            throw DriverExpectation.missing("one failed send of the answer")
        }
        return holder
    }

    /// The paths of all attempted Olm sends, including the transaction ID on each retry.
    private static func sendPaths(_ scenario: RelayScenario) -> [String] {
        scenario.relay.requests.filter { $0.path.hasPrefix(ToDeviceRelay.client + "sendToDevice/m.room.encrypted/") }.map(\.path)
    }

    /// A plaintext `m.secret.request` for `name` with request ID `id` from `asker`.
    private static func secretRequest(_ name: String, id: String, from asker: RelayDriver) -> JSONValue {
        ["action": "request", "name": .string(name), "requesting_device_id": .string(asker.device.rawValue), "request_id": .string(id)]
    }

    /// How many requests Fabric answered, refused, or still has an answer on the way for.
    private static func counts(_ scenario: RelayScenario) async throws -> RequestCounts {
        try await scenario.device.store.read { txn throws(StoreFailure) in
            RequestCounts(
                answered: try IncomingRequestStore.count(in: .answered, in: txn), refused: try IncomingRequestStore.count(in: .refused, in: txn),
                answering: try IncomingRequestStore.count(in: .answering, in: txn))
        }
    }
}

/// The incoming requests Fabric answered, refused, or still has an answer on the way for.
private struct RequestCounts: Sendable, Equatable {
    /// Answered.
    let answered: Int64
    /// Refused.
    let refused: Int64
    /// Answering.
    let answering: Int64

    /// The counts after sending or while an answer is pending.
    init(answered: Int64, refused: Int64, answering: Int64 = 0) {
        self.answered = answered
        self.refused = refused
        self.answering = answering
    }
}
