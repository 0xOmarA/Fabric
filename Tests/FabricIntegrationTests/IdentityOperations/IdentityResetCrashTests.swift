import FabricCore
import FabricE2EE
import FabricTestHarness
import FabricWork
import Testing

/// C67's single-process variant on tuwunel (EI 1.28, 4.3): `resetIdentity` killed in process at a crash point and
/// resumed on the same store converges, as the independent checker judges it. Every point is swept in process against
/// the key server double (`FabricRuntimeTests.IdentityResetCrashMatrixTests`); these two cases run the same path against
/// tuwunel's UIA, MSC3967 and backup-version rules with `checker.py` as the L3 oracle (EI 4.1).
extension IdentityOperationTests {
    /// The reset (on an account with recovery and a backup) killed once by a scoped `halt` after step 9, the default
    /// switch, and the compensated reset (the other device resets after our step 9) killed after compensation step 2,
    /// removing our copies: nothing after the point commits, a new engine resumes the journal from the store alone. The
    /// reset then ends consistent for the checker with the new recovery key (identity published and in secret storage
    /// under N only, the backup signed by the new master and its key under N); the compensated one leaves the other
    /// device's identity and default, with our N entries gone.
    @Test(arguments: [ResetCrashPoint.identityStep(9), .compensationStep(2)])
    func identityResetConvergesOnTuwunelAfterAHaltAtStepNineOrCompensationStepTwo(_ point: ResetCrashPoint) async throws {
        // Arrange
        let expectedCrashes = 1

        // Act
        let run =
            switch point {
            case .identityStep(let k): try await CrashRun.reset(crashingAfterStep: k)
            case .compensationStep(let k): try await CrashRun.compensation(crashingAfterStep: k)
            }

        // Assert
        #expect(run.crashes == expectedCrashes)
        switch point {
        case .identityStep:
            #expect(run.outcome == .succeeded)
            #expect(run.status == .ended(.succeeded))
            #expect(run.report.consistent, "\(run.report.problems)")
            #expect(run.report.backup?.signedByMaster == true)
        case .compensationStep:
            let other = try #require(run.other)
            #expect(run.outcome == .failed(.preconditionFailed))
            #expect(run.status == .ended(.concurrentReset))
            #expect(run.report.master == other.master)
            #expect(run.report.defaultKey == other.keyId)
            #expect(run.report.keyIds.values.allSatisfy { $0.count == 2 && $0.contains(other.keyId) })
            #expect(run.report.problems.allSatisfy { $0.contains("copies under other keys") })
        }
    }
}

/// A crash point of `resetIdentity`.
enum ResetCrashPoint: Sendable, CustomTestStringConvertible {
    /// `e2ee.afterIdentityStep(k)`.
    case identityStep(Int)
    /// `e2ee.afterCompensationStep(k)`.
    case compensationStep(Int)

    /// The point as written in rules.
    var testDescription: String {
        switch self {
        case .identityStep(let k): "afterIdentityStep(\(k))"
        case .compensationStep(let k): "afterCompensationStep(\(k))"
        }
    }
}
