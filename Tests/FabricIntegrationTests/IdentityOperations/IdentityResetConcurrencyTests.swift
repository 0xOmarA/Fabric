import FabricAPI
import FabricCore
import FabricE2EE
import FabricJSON
import FabricTestHarness
import FabricWork
import Foundation
import Testing

/// `resetIdentity` against another device's reset (EI 1.28 steps 5 to 11, compensation; attacks R1-B7,
/// R2-NOTIFICATIONS-07, R2-NOTIFICATIONS-08, R2-INTEGRITY-10): the other device is alice's second device
/// (`identity_driver.py`), which publishes its own identity and writes its secret storage as a plain client, at
/// an exact point of Fabric's journal; the checker judges the result from the server alone.
extension IdentityOperationTests {
    /// The other device resets after Fabric's step 7 (our secrets are under N, the default is still O), adding
    /// its secrets under its key K to the documents as a merging client: the check at step 8 finds another master
    /// published, so Fabric never writes the default key, removes exactly its N entries, clears N's description,
    /// and ends `concurrentReset`; each secret keeps K's entry and the O entry that was there before, and
    /// Fabric's verdict offers verification (`privateKeysMismatchPublished`).
    @Test
    func concurrentResetFromOtherDeviceAbortsBeforeDefaultKeyWrite() async throws {
        try await IdentityScenario.with { scenario in
            // Arrange
            let identity = try await scenario.establishIdentity()
            let old = try #require(try await scenario.checker.check(keys: [identity.keyBase64]).defaultKey)
            let other = Recorded<DriverReset>()
            scenario.device.sender.after(RequestMatch(.setAccountData, targetContains: "m.cross_signing.user_signing")) {
                other.record(try DriverReset(try await scenario.driver.send("full_reset", ["mode": "merge"])))
            }
            let mark = scenario.device.sender.requests.count

            // Act
            let run = try await scenario.device.perform(try PreparedIdentityOperation.resetIdentity())
            let outcome = try await scenario.settled(run)

            // Assert
            let reset = try #require(other.first)
            let report = try await scenario.checker.check(keys: [reset.key])
            let newKey = try #require(scenario.fabricDescribedKeyId())
            #expect(outcome == .failed(.preconditionFailed))
            #expect(try await scenario.device.status(run.id) == .ended(.concurrentReset))
            #expect(scenario.fabricWrites(to: "m.secret_storage.default_key", since: mark).count == 0)
            #expect(report.problems.count == 3)
            #expect(report.problems.allSatisfy { $0.contains("copies under other keys ['\(old)']") })
            #expect(report.master == reset.master)
            #expect(report.defaultKey == reset.keyId)
            #expect(report.keyIds.values.allSatisfy { Set($0) == [reset.keyId, old] })
            #expect(report.keyIds.values.allSatisfy { !$0.contains(newKey) })
            #expect(try await scenario.accountData("m.secret_storage.key.\(newKey)")?.members.isEmpty ?? true)
            #expect(try await scenario.verdict() == .privateKeysMismatchPublished([.master, .selfSigning, .userSigning]))
            #expect(scenario.device.sender.hookFailures == [])
        }
    }

    /// The other device resets between Fabric's steps 6 and 7, writing each secret document whole with only its
    /// key K: Fabric's step 7 adds N to the document the other device wrote and keeps K's entry byte for byte,
    /// and compensation removes exactly our N entries, so each secret ends with the other device's entry alone,
    /// unchanged (attack R2-NOTIFICATIONS-07).
    @Test
    func concurrentResetDuringSecretWritesLeavesOtherDevicesSecretsIntact() async throws {
        try await IdentityScenario.with { scenario in
            // Arrange
            _ = try await scenario.establishIdentity()
            let other = Recorded<DriverReset>()
            let written = Recorded<SecretDocuments>()
            scenario.device.sender.after(RequestMatch(.setAccountData, targetContains: "m.secret_storage.key.")) {
                other.record(try DriverReset(try await scenario.driver.send("full_reset", ["mode": "replace"])))
                written.record(try await scenario.crossSigningDocuments())
            }
            let mark = scenario.device.sender.requests.count

            // Act
            let run = try await scenario.device.perform(try PreparedIdentityOperation.resetIdentity())
            let outcome = try await scenario.settled(run)

            // Assert
            let reset = try #require(other.first)
            let theirs = try #require(written.first)
            let final = try await scenario.crossSigningDocuments()
            let report = try await scenario.checker.check(keys: [reset.key])
            #expect(outcome == .failed(.preconditionFailed))
            #expect(scenario.fabricWrites(to: "m.cross_signing.", since: mark).count >= 3)
            #expect(final == theirs)
            #expect(report.consistent, "\(report.problems)")
            #expect(report.keyIds["m.cross_signing.master"] == [reset.keyId])
            #expect(report.master == reset.master)
            #expect(scenario.device.sender.hookFailures == [])
        }
    }

    /// The old recovery key O, which the user may be resetting because someone else knows it, never opens any of
    /// the new private keys: after every Fabric request of the reset the checker decrypts every secret entry
    /// with O, and no plaintext it opens derives a new published key; after the reset O opens nothing at all
    /// (EI 1.28 step 11; attack R2-NOTIFICATIONS-08).
    @Test
    func resetNeverEncryptsNewKeysUnderOldRecoveryKey() async throws {
        try await IdentityScenario.with { scenario in
            // Arrange
            let identity = try await scenario.establishIdentity()
            let opened = Recorded<OpenedEntry>()
            scenario.device.sender.afterEvery { request in
                guard request.operation == .setAccountData else {
                    return
                }
                for entry in try await scenario.checker.opened(by: identity.keyBase64) {
                    opened.record(entry)
                }
            }

            // Act
            let reset = try PreparedIdentityOperation.resetIdentity()
            let outcome = try await scenario.settled(try await scenario.device.perform(reset))
            scenario.device.sender.stopObserving()

            // Assert
            let report = try await scenario.checker.check(keys: [try IdentityScenario.base64(of: try #require(reset.recoveryKey))])
            let newKeys = Set(report.published.values)
            let afterwards = try await scenario.checker.opened(by: identity.keyBase64)
            #expect(outcome == .succeeded)
            #expect(report.consistent, "\(report.problems)")
            #expect(newKeys.count == 3)
            #expect(!opened.all.isEmpty)
            #expect(opened.all.allSatisfy { entry in entry.publicKey.map { !newKeys.contains($0) } ?? true })
            #expect(afterwards == [])
            #expect(scenario.device.sender.hookFailures == [])
        }
    }

    /// Fabric's step 9 lands on the server but its answer is lost, and the other device completes a reset (a
    /// merging client) before Fabric retries: the write resumes from its check (step 8), which finds the other
    /// master, so Fabric never sends the default key again; compensation finds the default no longer N and leaves
    /// it, and removes its N entries; the default stays the other device's, and each secret holds that device's
    /// entry and the O entry it found, never N (attack R2-INTEGRITY-10).
    @Test
    func lostDefaultKeyResponseThenOtherDeviceResetNeverSwitchesToStaleKey() async throws {
        try await IdentityScenario.with { scenario in
            // Arrange
            let identity = try await scenario.establishIdentity()
            let old = try #require(try await scenario.checker.check(keys: [identity.keyBase64]).defaultKey)
            let other = Recorded<DriverReset>()
            scenario.device.sender.afterLosingResponse(RequestMatch(.setAccountData, targetContains: "m.secret_storage.default_key")) {
                other.record(try DriverReset(try await scenario.driver.send("full_reset", ["mode": "merge"])))
            }
            let advanced = scenario.device.advances.count
            let mark = scenario.device.sender.requests.count

            // Act
            let run = try await scenario.device.perform(try PreparedIdentityOperation.resetIdentity())
            let outcome = try await scenario.settled(run)

            // Assert
            let reset = try #require(other.first)
            let report = try await scenario.checker.check(keys: [reset.key])
            let pointer = try await scenario.accountData("m.secret_storage.default_key")
            #expect(outcome == .failed(.preconditionFailed))
            #expect(try await scenario.device.status(run.id) == .ended(.concurrentReset))
            #expect(scenario.fabricWrites(to: "m.secret_storage.default_key", since: mark).count == 1)
            #expect(pointer?["key"] == .string(reset.keyId))
            #expect(report.master == reset.master)
            #expect(report.keyIds.values.allSatisfy { Set($0) == [reset.keyId, old] })
            #expect(report.problems.allSatisfy { $0.contains("copies under other keys ['\(old)']") })
            // The check that finds the other identity reads it once more, a second later, before it undoes anything (B-6).
            #expect(
                scenario.device.advances.since(advanced) == [
                    ClockAdvance(label: OutcomeDriver.retryTimer, after: .seconds(2)), ClockAdvance(label: OutcomeDriver.publicationPause, after: .seconds(1)),
                ])
            #expect(scenario.device.sender.hookFailures == [])
        }
    }

    /// Fabric's step 9 lands but its answer is lost, and the other device publishes a new identity without
    /// touching secret storage: the write resumes from step 8, which finds the other master, and compensation,
    /// although the switch was never confirmed, first moves the default from N back to O, then removes our N
    /// entries and clears N's description; the default never names a key without a description (EI 1.28).
    @Test
    func lostDefaultKeyResponseThenOtherDevicePublishesSwitchesDefaultBackToOldKey() async throws {
        try await IdentityScenario.with { scenario in
            // Arrange
            let identity = try await scenario.establishIdentity()
            let old = try #require(try await scenario.checker.check(keys: [identity.keyBase64]).defaultKey)
            let other = Recorded<String>()
            scenario.device.sender.afterLosingResponse(RequestMatch(.setAccountData, targetContains: "m.secret_storage.default_key")) {
                other.record(try await scenario.driver.send("bootstrap_identity").member("public").decode(String.self, at: "master"))
            }
            let advanced = scenario.device.advances.count
            let mark = scenario.device.sender.requests.count

            // Act
            let run = try await scenario.device.perform(try PreparedIdentityOperation.resetIdentity())
            let outcome = try await scenario.settled(run)

            // Assert
            let master = try #require(other.first)
            let newKey = try #require(scenario.fabricDescribedKeyId())
            let report = try await scenario.checker.check(keys: [identity.keyBase64])
            let pointer = try await scenario.accountData("m.secret_storage.default_key")
            #expect(outcome == .failed(.preconditionFailed))
            #expect(try await scenario.device.status(run.id) == .ended(.concurrentReset))
            #expect(scenario.fabricWrites(to: "m.secret_storage.default_key", since: mark).count == 2)
            #expect(pointer?["key"] == .string(old))
            #expect(report.master == master)
            #expect(report.keyIds.count == 3)
            #expect(report.keyIds.values.allSatisfy { $0 == [old] })
            #expect(try await scenario.accountData("m.secret_storage.key.\(newKey)")?.members.isEmpty ?? true)
            // The check that finds the other identity reads it once more, a second later, before it undoes anything (B-6).
            #expect(
                scenario.device.advances.since(advanced) == [
                    ClockAdvance(label: OutcomeDriver.retryTimer, after: .seconds(2)), ClockAdvance(label: OutcomeDriver.publicationPause, after: .seconds(1)),
                ])
            #expect(scenario.device.sender.hookFailures == [])
        }
    }

    /// A step-7 write of `m.cross_signing.self_signing` lands but its answer is lost, and the other device
    /// publishes a new identity: the write resumes from step 5, which finds the other master and compensates
    /// rather than ending, so the two N entries written (master, self-signing) and N's description, confirmed
    /// at step 6, are removed with two more writes, and the default was never written (EI 1.28).
    @Test
    func lostSecretWriteResponseThenOtherDevicePublishesRemovesOurEntriesAtStepFive() async throws {
        try await IdentityScenario.with { scenario in
            // Arrange
            let identity = try await scenario.establishIdentity()
            let old = try #require(try await scenario.checker.check(keys: [identity.keyBase64]).defaultKey)
            let other = Recorded<String>()
            scenario.device.sender.afterLosingResponse(RequestMatch(.setAccountData, targetContains: "m.cross_signing.self_signing")) {
                other.record(try await scenario.driver.send("bootstrap_identity").member("public").decode(String.self, at: "master"))
            }
            let advanced = scenario.device.advances.count
            let mark = scenario.device.sender.requests.count

            // Act
            let run = try await scenario.device.perform(try PreparedIdentityOperation.resetIdentity())
            let outcome = try await scenario.settled(run)

            // Assert
            let master = try #require(other.first)
            let newKey = try #require(scenario.fabricDescribedKeyId())
            let report = try await scenario.checker.check(keys: [identity.keyBase64])
            #expect(outcome == .failed(.preconditionFailed))
            #expect(try await scenario.device.status(run.id) == .ended(.concurrentReset))
            #expect(scenario.fabricWrites(to: "m.cross_signing.", since: mark).count == 4)
            #expect(scenario.fabricWrites(to: "m.secret_storage.default_key", since: mark).count == 0)
            #expect(report.defaultKey == old)
            #expect(report.master == master)
            #expect(report.keyIds.count == 3)
            #expect(report.keyIds.values.allSatisfy { $0 == [old] })
            #expect(try await scenario.accountData("m.secret_storage.key.\(newKey)")?.members.isEmpty ?? true)
            // The check that finds the other identity reads it once more, a second later, before it undoes anything (B-6).
            #expect(
                scenario.device.advances.since(advanced) == [
                    ClockAdvance(label: OutcomeDriver.retryTimer, after: .seconds(2)), ClockAdvance(label: OutcomeDriver.publicationPause, after: .seconds(1)),
                ])
            #expect(scenario.device.sender.hookFailures == [])
        }
    }

    /// `changeRecoveryKey` while another device switches the default to its own key D after Fabric stored its
    /// secrets under N: the compare-and-set switch fails, Fabric removes the N entries it added and clears N's
    /// description, and ends `concurrentRecoveryKeyChange`; the default stays D and every secret keeps its
    /// copy under the old key O (EI 1.28).
    @Test
    func concurrentRecoveryKeyChangeIsDetectedNotClobbered() async throws {
        try await IdentityScenario.with { scenario in
            // Arrange
            let identity = try await scenario.establishIdentity()
            let before = try await scenario.checker.check(keys: [identity.keyBase64])
            let theirs = Recorded<String>()
            scenario.device.sender.after(RequestMatch(.setAccountData, targetContains: "m.cross_signing.user_signing")) {
                let key = try await scenario.driver.send("new_secret_storage_key")
                try await scenario.driver.send("describe_key", ["key_id": try key.member("key_id").value(), "description": try key.member("description").value()])
                try await scenario.driver.send("set_default", ["key_id": try key.member("key_id").value()])
                theirs.record(try key.decode(String.self, at: "key_id"))
            }
            let mark = scenario.device.sender.requests.count

            // Act
            let run = try await scenario.device.perform(try PreparedIdentityOperation.changeRecoveryKey(to: .random))
            let outcome = try await scenario.settled(run)

            // Assert
            let otherKey = try #require(theirs.first)
            let newKey = try #require(scenario.fabricDescribedKeyId())
            let after = try await scenario.checker.check(keys: [identity.keyBase64])
            let pointer = try await scenario.accountData("m.secret_storage.default_key")
            #expect(outcome == .failed(.preconditionFailed))
            #expect(try await scenario.device.status(run.id) == .ended(.concurrentRecoveryKeyChange))
            #expect(scenario.fabricWrites(to: "m.secret_storage.default_key", since: mark).count == 0)
            #expect(pointer?["key"] == .string(otherKey))
            #expect(after.keyIds == before.keyIds)
            #expect(try await scenario.accountData("m.secret_storage.key.\(newKey)")?.members.isEmpty ?? true)
            #expect(scenario.device.sender.hookFailures == [])
        }
    }
}
