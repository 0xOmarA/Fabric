import FabricAPI
import FabricCore
import FabricCrypto
import FabricE2EE
import FabricJSON
import FabricStore
import FabricWork
import Foundation
import Testing

/// EI 1.28 step 3 against reads that lag behind the identity upload (B-6, C67): the sender answers `/keys/query` after
/// `device_signing/upload` with the answer the server gave before it, as a worker or cache that has not caught up does.
/// The upload was accepted, so the private keys it was made from are never dropped on such a read.
extension IdentityOperationTests {
    /// Two reads after the upload still show no identity: the check reads again after its pauses, the third read shows
    /// the generated master, and the bootstrap succeeds holding the private keys of the identity the server publishes.
    @Test
    func readsThatHaveNotCaughtUpAreReadAgainAndTheBootstrapSucceeds() async throws {
        try await IdentityScenario.with { scenario in
            // Arrange
            let sender = scenario.device.sender
            sender.after(RequestMatch(.uploadCrossSigningKeys)) { sender.answerWithEarlier(DeviceKeysQuery.self, times: 2) }

            // Act
            let run = try await scenario.device.perform(try PreparedIdentityOperation.bootstrapCrossSigning())
            let outcome = try await scenario.settled(run)
            let published = try await scenario.checker.check(keys: []).master
            let held = try await Self.heldMaster(scenario)

            // Assert
            #expect(scenario.device.sender.servedEarlier.count == 2, "earlier answers served")
            #expect(outcome == .succeeded)
            #expect(try await scenario.device.status(run.id) == .ended(.succeeded))
            #expect(Self.ownKeyReadsAfterUpload(sender) >= 3)
            #expect(held != nil)
            #expect(held == published)
        }
    }

    /// Every read the check makes shows no identity: after its last read the operation ends `publicationUnconfirmed`,
    /// having read exactly `PublicationReads.limit` times, and the private keys of the identity the server publishes are
    /// held, so nothing generated is lost.
    @Test
    func readsThatNeverCatchUpEndUnconfirmedAndKeepTheKeys() async throws {
        try await IdentityScenario.with { scenario in
            // Arrange
            let sender = scenario.device.sender
            sender.after(RequestMatch(.uploadCrossSigningKeys)) { sender.answerWithEarlier(DeviceKeysQuery.self, times: 1_000) }

            // Act
            let run = try await scenario.device.perform(try PreparedIdentityOperation.bootstrapCrossSigning())
            let outcome = try await scenario.settled(run)
            let published = try await scenario.checker.check(keys: []).master
            let held = try await Self.heldMaster(scenario)

            // Assert
            #expect(scenario.device.sender.servedEarlier.count >= 8, "earlier answers served")
            #expect(outcome == .failed(.preconditionFailed))
            #expect(try await scenario.device.status(run.id) == .ended(.publicationUnconfirmed))
            #expect(Self.ownKeyReadsAfterUpload(sender) >= 8)
            #expect(published != nil)
            #expect(held == published)
        }
    }

    /// Another device publishes its own identity right after ours: the reads show that other master, so the operation ends
    /// `resetSuperseded` as before, and holds no key of the identity that lost.
    @Test
    func anotherIdentityOnTwoReadsEndsSuperseded() async throws {
        try await IdentityScenario.with { scenario in
            // Arrange
            let sender = scenario.device.sender
            let other = Recorded<DriverReset>()
            sender.after(RequestMatch(.uploadCrossSigningKeys)) {
                other.record(try DriverReset(try await scenario.driver.send("full_reset", ["mode": "merge"])))
            }

            // Act
            let run = try await scenario.device.perform(try PreparedIdentityOperation.bootstrapCrossSigning())
            let outcome = try await scenario.settled(run)
            let held = try await Self.heldMaster(scenario)

            // Assert
            let reset = try #require(other.first)
            #expect(outcome == .failed(.preconditionFailed))
            #expect(try await scenario.device.status(run.id) == .ended(.resetSuperseded))
            #expect(held == nil)
            #expect(!reset.master.isEmpty)
        }
    }

    /// Another device publishes an identity just before ours replaces it, and the first read after our upload comes from
    /// a worker that still holds that one: one read of a third master is read again, the next shows ours, and the
    /// bootstrap succeeds. Ending on that one read would drop the keys of the identity the server publishes.
    @Test
    func aThirdIdentityOnOneReadIsReadAgainAndTheBootstrapSucceeds() async throws {
        try await IdentityScenario.with { scenario in
            // Arrange
            let sender = scenario.device.sender
            let other = Recorded<String>()
            sender.before(RequestMatch(.uploadCrossSigningKeys)) {
                other.record(try await Self.publishAThirdIdentityAndReadIt(scenario))
                sender.answerWithEarlier(DeviceKeysQuery.self, times: 1)
            }

            // Act
            let run = try await scenario.device.perform(try PreparedIdentityOperation.bootstrapCrossSigning())
            let outcome = try await scenario.settled(run)
            let published = try await scenario.checker.check(keys: []).master
            let held = try await Self.heldMaster(scenario)

            // Assert
            #expect(scenario.device.sender.servedEarlier.count == 1, "earlier answers served")
            let third = try #require(other.first)
            #expect(outcome == .succeeded)
            #expect(try await scenario.device.status(run.id) == .ended(.succeeded))
            #expect(held == published)
            #expect(published != third)
            #expect(scenario.device.sender.hookFailures == [])
        }
    }

    /// The same third identity on the first read of a reset's step 5, after step 3 saw ours: read again, the next read
    /// shows ours, and the reset succeeds instead of undoing its secret-storage writes as if another device had reset.
    @Test
    func aThirdIdentityOnOneReadAtStepFiveIsReadAgainAndTheResetSucceeds() async throws {
        try await IdentityScenario.with { scenario in
            // Arrange
            _ = try await scenario.establishIdentity()
            let sender = scenario.device.sender
            let third = Recorded<EarlierAnswer>()
            sender.before(RequestMatch(.uploadCrossSigningKeys)) {
                _ = try await Self.publishAThirdIdentityAndReadIt(scenario)
                if let answer = sender.lastAnswer(DeviceKeysQuery.self) {
                    third.record(answer)
                }
            }
            sender.after(RequestMatch(.uploadCrossSigningSignatures)) {
                if let answer = third.first {
                    sender.answer(DeviceKeysQuery.self, with: answer, times: 1, after: 1)
                }
            }

            // Act
            let run = try await scenario.device.perform(try PreparedIdentityOperation.resetIdentity())
            let outcome = try await scenario.settled(run)
            let published = try await scenario.checker.check(keys: []).master
            let held = try await Self.heldMaster(scenario)

            // Assert
            #expect(scenario.device.sender.servedEarlier.count == 1, "earlier answers served")
            #expect(outcome == .succeeded)
            #expect(try await scenario.device.status(run.id) == .ended(.succeeded))
            #expect(held == published)
            #expect(scenario.device.sender.hookFailures == [])
        }
    }

    /// Step 3 of a reset sees the new identity; the next two reads, at step 5, still show the identity from before the
    /// reset: they are read again, and the reset succeeds (on develop it undid its writes and said another device reset).
    @Test
    func aLaggingReadAtStepFiveIsReadAgainAndTheResetSucceeds() async throws {
        try await IdentityScenario.with { scenario in
            // Arrange
            _ = try await scenario.establishIdentity()
            let sender = scenario.device.sender
            let before = Recorded<EarlierAnswer>()
            sender.before(RequestMatch(.uploadCrossSigningKeys)) {
                if let answer = sender.lastAnswer(DeviceKeysQuery.self) {
                    before.record(answer)
                }
            }
            sender.after(RequestMatch(.uploadCrossSigningSignatures)) {
                if let answer = before.first {
                    sender.answer(DeviceKeysQuery.self, with: answer, times: 2, after: 1)
                }
            }

            // Act
            let run = try await scenario.device.perform(try PreparedIdentityOperation.resetIdentity())
            let outcome = try await scenario.settled(run)
            let published = try await scenario.checker.check(keys: []).master
            let held = try await Self.heldMaster(scenario)

            // Assert
            #expect(scenario.device.sender.servedEarlier.count == 2, "earlier answers served")
            #expect(outcome == .succeeded)
            #expect(try await scenario.device.status(run.id) == .ended(.succeeded))
            #expect(held == published)
        }
    }

    /// Every read of a reset's step 5 shows the identity from before the reset (steps 3 and 4 saw the new one): the step
    /// reads until its eight reads run out, then goes on as step 3 found, and the reset succeeds with the identity the
    /// server publishes.
    @Test
    func readsAtStepFiveThatNeverCatchUpLetTheResetGoOn() async throws {
        try await IdentityScenario.with { scenario in
            // Arrange
            _ = try await scenario.establishIdentity()
            let sender = scenario.device.sender
            let before = Recorded<EarlierAnswer>()
            sender.before(RequestMatch(.uploadCrossSigningKeys)) {
                if let answer = sender.lastAnswer(DeviceKeysQuery.self) {
                    before.record(answer)
                }
            }
            sender.after(RequestMatch(.uploadCrossSigningSignatures)) {
                if let answer = before.first {
                    sender.answer(DeviceKeysQuery.self, with: answer, times: 8, after: 1)
                }
            }

            // Act
            let run = try await scenario.device.perform(try PreparedIdentityOperation.resetIdentity())
            let outcome = try await scenario.settled(run)
            let published = try await scenario.checker.check(keys: []).master
            let held = try await Self.heldMaster(scenario)

            // Assert
            #expect(scenario.device.sender.servedEarlier.count == 8, "earlier answers served")
            #expect(before.first != nil)
            #expect(outcome == .succeeded)
            #expect(try await scenario.device.status(run.id) == .ended(.succeeded))
            #expect(held == published)
            #expect(Self.ownKeyReadsAfterUpload(sender) >= 10)
        }
    }

    /// Another device of alice publishes an identity of its own, and Fabric's sender reads alice's keys once without
    /// storing the answer, so the sender holds an answer showing that identity; returns its master.
    private static func publishAThirdIdentityAndReadIt(_ scenario: IdentityScenario) async throws -> String {
        let third = try await scenario.driver.send("bootstrap_identity").member("public").decode(String.self, at: "master")
        let own = scenario.device.own
        _ = try await scenario.device.sender.send(
            DeviceKeysQuery(users: [own.user]), scope: own.scope, options: SendOptions(priority: .userInitiated, trace: TraceID.random()))
        return third
    }

    /// The master public key whose private half this Mac holds, unpadded Base64.
    private static func heldMaster(_ scenario: IdentityScenario) async throws -> String? {
        try await scenario.device.store.read { txn throws(StoreFailure) -> String? in
            guard case .found(let key) = try PrivateKeyStore.key(.master, in: txn) else {
                return nil
            }
            return Base64.encode(key.publicKey)
        }
    }

    /// The `/keys/query` requests sent after the identity upload, answered or served stale.
    private static func ownKeyReadsAfterUpload(_ sender: InterleavingSender) -> Int {
        let requests = sender.requests
        guard let upload = requests.firstIndex(where: { $0.operation == .uploadCrossSigningKeys }) else {
            return 0
        }
        return requests[(upload + 1)...].filter { $0.operation == .queryKeys }.count
    }
}
