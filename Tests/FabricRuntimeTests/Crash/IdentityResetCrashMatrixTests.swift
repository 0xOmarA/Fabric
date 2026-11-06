import FabricCore
import FabricCrypto
import FabricE2EE
import FabricTestScratchTesting
import FabricWork
import Testing

/// C67 in process (EI 1.28, 4.3; docs/TESTING.md rule 5): `resetIdentity` killed by a scoped `halt` at each of its crash
/// points and resumed from its journal on the same store converges, as `checker.py`'s rules judge the key server's state.
/// Production's identity operations, intent engine and store run against `IdentityKeyServer`, an in-process server of
/// tuwunel's key, account-data and backup-version rules; the two tuwunel cases of
/// `IdentityOperationTests/identityResetConvergesOnTuwunelAfterAHaltAtStepNineOrCompensationStepTwo` judge the same
/// path on a real server with `checker.py` itself.
@Suite(.scratchDirectory)
struct IdentityResetCrashMatrixTests {
    /// Each crash point `e2ee.afterIdentityStep(k)` of the thirteen steps (on an account with recovery and a backup, so
    /// step 12 carries the backup forward) and `e2ee.afterCompensationStep(k)` of the three compensation steps (the other
    /// device resets after our step 9) kills the first engine's crash world once, at exactly that point: nothing it does
    /// afterwards commits or reaches the server. New engines resume the journal from the store alone. Every reset then
    /// ends succeeded and consistent with the new recovery key (identity published and in secret storage under N only,
    /// the backup signed by the new master and its key under N); every compensated reset ends `concurrentReset` with the
    /// other device's identity and default, its copies kept and ours gone. Step 13's commit ends the journal, so its point
    /// is never reached. Afterwards a fresh engine finds nothing to do: no live intent, no request.
    @Test(arguments: ResetCrashPoint.all)
    func resetIdentityEndsAsTheJournalSaysAfterAHaltAtEveryStepOnTheKeyServer(_ point: ResetCrashPoint) async throws {
        // Arrange
        let unit = try await IdentityResetUnit.make()
        let recoveryKey = try await unit.establishIdentity()
        let reset = try PreparedIdentityOperation.resetIdentity()
        let newKey = try SecretStorageKey(recoveryKey: try #require(reset.recoveryKey))
        switch point {
        case .identityStep: try await unit.enableBackup(recoveryKey)
        case .compensationStep: unit.server.armOtherDeviceReset()
        }

        // Act
        let run = try await unit.run(reset, haltingAt: point)
        let other = unit.server.otherReset
        let report = KeyServerChecker.check(unit.server.snapshot, keys: [other?.key ?? newKey])

        // Assert
        #expect(run.haltedAt == (point.isReachable ? point.testDescription : nil))
        #expect(run.requestsAfterEnd == 0)
        #expect(run.liveIntentsAfterEnd == 0)
        #expect(unit.server.unserved == [])
        switch point {
        case .identityStep:
            #expect(run.outcome == .succeeded)
            #expect(run.status == .ended(.succeeded))
            #expect(report.consistent, "\(report.problems)")
            #expect(report.backup?.signedByMaster == true)
        case .compensationStep:
            let other = try #require(other)
            #expect(run.outcome == .failed(.preconditionFailed))
            #expect(run.status == .ended(.concurrentReset))
            #expect(report.master == other.master)
            #expect(report.defaultKey == other.keyId)
            #expect(report.keyIds.values.allSatisfy { $0.count == 2 && $0.contains(other.keyId) })
            #expect(report.problems.allSatisfy { $0.contains("copies under other keys") })
        }
    }
}
