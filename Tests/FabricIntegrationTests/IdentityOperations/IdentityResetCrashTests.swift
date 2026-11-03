import FabricCore
import FabricE2EE
import FabricTestHarness
import FabricWork
import Testing

/// C67's single-process variant (EI 1.28, 4.3): `resetIdentity` killed in process at each of its crash points and
/// resumed on the same store converges, as the independent checker judges it.
extension IdentityOperationTests {
    /// Each crash point `e2ee.afterIdentityStep(k)` of the thirteen steps (on an account with recovery and a
    /// backup, so step 12 carries the backup forward) and `e2ee.afterCompensationStep(k)` of the three
    /// compensation steps (the other device resets after our step 9) kills the engine's crash scope once (a `halt`:
    /// nothing after the point commits), losing whatever was in flight; a new engine resumes the journal from the
    /// store alone. Every reset then ends consistent for the
    /// checker with the new recovery key (identity published and in secret storage under N only, the backup
    /// signed by the new master and its key under N); every compensated reset leaves the other device's identity
    /// and default, with our N entries gone. Step 13's commit ends the journal, so its point is never reached and
    /// the run after it finds nothing to do.
    @Test(.reservedServerSlots(1), arguments: ResetCrashPoint.all)
    func identityResetConvergesAfterCrashAtEveryStepInOneProcess(_ point: ResetCrashPoint) async throws {
        // Arrange
        let expectedCrashes = point.isReachable ? 1 : 0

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

    /// Every point: the thirteen journal steps and the three compensation steps.
    static let all: [ResetCrashPoint] = (1...13).map { .identityStep($0) } + (1...3).map { .compensationStep($0) }

    /// Whether a run reaches the point (step 13 is the journal's last commit; no request follows it).
    var isReachable: Bool {
        switch self {
        case .identityStep(let k): k < 13
        case .compensationStep: true
        }
    }

    /// The point as written in rules.
    var testDescription: String {
        switch self {
        case .identityStep(let k): "afterIdentityStep(\(k))"
        case .compensationStep(let k): "afterCompensationStep(\(k))"
        }
    }
}
