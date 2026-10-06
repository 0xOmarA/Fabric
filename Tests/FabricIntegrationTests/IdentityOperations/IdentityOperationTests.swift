import FabricAPI
import FabricCore
import FabricE2EE
import FabricJSON
import FabricStore
import FabricTestHarness
import FabricTestScratchTesting
import FabricWork
import Foundation
import Testing

/// W8.2's identity operations against tuwunel (EI 1.25 to 1.28; C67, C71, C73): Fabric's device runs the
/// journaled operations through DC's real shared-document editor, alice's second device (`identity_driver.py`)
/// plays the other client, and `checker.py` judges the server's state from the spec alone (L3; tuwunel's
/// signature checks and UIA are L1).
///
/// One serialized suite, extended across files: the crash points the reset tests arm are process-wide, so no
/// other identity operation may run while one is armed.
@Suite(.scratchDirectory, .serialized)
struct IdentityOperationTests {
    /// Fabric bootstraps cross-signing silently and sets up recovery with a random key: the checker, given only
    /// that recovery key, finds the default key opening every cross-signing secret, each deriving the published
    /// key, no copy under another key, and Fabric's own verdict is `consistent`.
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(4)))
    func bootstrapThenRecoverySetupIsConsistentForTheChecker() async throws {
        try await IdentityScenario.with { scenario in
            // Arrange
            let identity = try await scenario.establishIdentity()

            // Act
            let report = try await scenario.checker.check(keys: [identity.keyBase64])
            let verdict = try await scenario.verdict()

            // Assert
            #expect(report.problems == [])
            #expect(report.consistent)
            #expect(verdict == .consistent)
        }
    }

    /// A wrong password at the reset's UIA prompt is answered with a new challenge that names the rejection: the
    /// operation parks again at the prompt, the published identity and secret storage are exactly as before, and
    /// the right password then completes the reset (element-x-android#4280, EI 1.28).
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(4)))
    func wrongUiaPasswordRepromptsWithoutPartialState() async throws {
        try await IdentityScenario.with { scenario in
            // Arrange
            let identity = try await scenario.establishIdentity()
            let before = try await scenario.checker.check(keys: [identity.keyBase64])
            let reset = try PreparedIdentityOperation.resetIdentity()
            let run = try await scenario.device.perform(reset)

            // Act
            let wrong = try await scenario.device.answer(run.id, password: "not-the-password")
            let challenge = try await scenario.device.challenge(of: run.id)
            let between = try await scenario.checker.check(keys: [identity.keyBase64])
            let right = try await scenario.device.answer(run.id, password: scenario.alice.password)
            let after = try await scenario.checker.check(keys: [try IdentityScenario.base64(of: try #require(reset.recoveryKey))])

            // Assert
            #expect(run.outcome == .parked(.interactiveAuthRequired))
            #expect(wrong == .parked(.interactiveAuthRequired))
            #expect(challenge?.stageError != StageError.none)
            #expect(between.master == before.master)
            #expect(between.defaultKey == before.defaultKey)
            #expect(between.keyIds == before.keyIds)
            #expect(between.consistent)
            #expect(right == .succeeded || right == .removed)
            #expect(after.master != before.master)
            #expect(after.consistent, "\(after.problems)")
        }
    }
}
