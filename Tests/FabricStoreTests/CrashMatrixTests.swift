import FabricCore
import FabricStore
import FabricTestScratchTesting
import FabricTestStore
import Foundation
import Synchronization
import Testing

/// Crash matrices (docs/TESTING.md "Crash injection", DC 20.3, CR-W13-32): every boundary of an operation is found by
/// two dry runs, killed once and twice, and each successor's state judged; nondeterminism, lost scope propagation,
/// missed kills and out-of-scope commits fail the matrix.
@Suite(.scratchDirectory)
struct CrashMatrixTests {
    /// Two probe writes with a named point after each, recovered by writing what is missing: every boundary is listed
    /// in order, killed once with the right state recovered, and killed again in recovery wherever the recovery reaches
    /// a boundary of the same name.
    @Test func resumingRecoveryHoldsAtEveryBoundaryKilledOnceAndTwice() async throws {
        // Arrange
        let scenario = ProbeWrites(labels: ["a", "b"], recovery: .writesWhatIsMissing)

        // Act
        let report = try await CrashMatrix.run(scenario: scenario) { _, labels in Self.exactlyOnce(["a", "b"], labels) }

        // Assert
        #expect(report.findings.map(\.description) == [])
        #expect(report.boundaries.map(\.text) == [
            "lease.afterBump#1",
            "store.beforeCommit#1", "store.afterCommit#1", "probe.afterWrite(1)#1",
            "store.beforeCommit#2", "store.afterCommit#2", "probe.afterWrite(2)#2",
        ])
        #expect(report.cases.map(\.description) == Self.resumingCases)
    }

    /// With its state under the root, the same scenario gets the same boundaries and the same cases, killed once and
    /// twice, from two runs of the operation: the second images the root at every boundary instead of a run killed at
    /// each, and boundaries with nothing written between them share one image and one successor. Nine recoveries: the
    /// uninterrupted one; one per distinct image (the bump, before the first commit, after it until the second, after
    /// the second); and one per distinct image those successors took at their first boundary of the same names (the
    /// bump, before the first commit, before and after the one commit the successor of the first commit makes). The
    /// killing matrix needs twenty and fourteen killed operations.
    @Test func imagedMatrixJudgesTheKillingMatrixsCasesFromTwoOperationRuns() async throws {
        // Arrange
        let scenario = ProbeWrites(labels: ["a", "b"], recovery: .writesWhatIsMissing, surviving: .underTheRoot)

        // Act
        let report = try await CrashMatrix.run(scenario: scenario) { _, labels in Self.exactlyOnce(["a", "b"], labels) }

        // Assert
        #expect(report.findings.map(\.description) == [])
        #expect(report.cases.map(\.description) == Self.resumingCases)
        #expect(scenario.operationRuns == 2)
        #expect(scenario.recoveries == 9)
    }

    /// A matrix that selects two point names, or the positions of the first commit's two boundaries and the probe
    /// point after it, kills only there, once and twice, with the cases a full matrix judges at those boundaries,
    /// whether it kills a run per boundary or images one run; its report still lists every boundary the operation
    /// reached, the unselected ones included (CR-W13-76).
    @Test(arguments: [CrashSurvivingState.outsideTheRoot, .underTheRoot])
    func selectedMatrixKillsOnlyTheSelectedBoundariesAndStillListsEveryBoundary(surviving: CrashSurvivingState) async throws {
        // Arrange
        let scenario = ProbeWrites(labels: ["a", "b"], recovery: .writesWhatIsMissing, surviving: surviving)
        let oracle: @Sendable (CrashMatrixCase, [String]) -> [String] = { _, labels in Self.exactlyOnce(["a", "b"], labels) }

        // Act
        let named = try await CrashMatrix.run(scenario: scenario, killing: .named(["store.afterCommit", "probe.afterWrite"]), oracle: oracle)
        let positioned = try await CrashMatrix.run(scenario: scenario, killing: .positions(1..<4), oracle: oracle)

        // Assert
        #expect(named.findings.map(\.description) == [])
        #expect(positioned.findings.map(\.description) == [])
        #expect(named.boundaries.count == 7)
        #expect(positioned.boundaries.count == 7)
        #expect(named.cases.map(\.description) == [
            "uninterrupted",
            "killed at store.afterCommit#1", "killed at store.afterCommit#1, then in recovery at store.afterCommit#1",
            "killed at probe.afterWrite(1)#1",
            "killed at store.afterCommit#2",
            "killed at probe.afterWrite(2)#2",
        ])
        #expect(positioned.cases.map(\.description) == [
            "uninterrupted",
            "killed at store.beforeCommit#1", "killed at store.beforeCommit#1, then in recovery at store.beforeCommit#1",
            "killed at store.afterCommit#1", "killed at store.afterCommit#1, then in recovery at store.afterCommit#1",
            "killed at probe.afterWrite(1)#1",
        ])
    }

    /// An imaged matrix that selects the first commit's two boundaries and the probe point after it images the root at
    /// those three boundaries alone, not at every reach of their names (the second commit's two and its probe point too):
    /// each image costs a file-by-file comparison of the root and often a copy, so a case selecting a few boundaries of
    /// a long operation pays for those only (CR-CRYPTO).
    @Test func imagedMatrixImagesTheRootOnlyAtTheSelectedBoundaries() async throws {
        // Arrange
        let scenario = ProbeWrites(labels: ["a", "b"], recovery: .writesWhatIsMissing, surviving: .underTheRoot)

        // Act
        let report = try await CrashMatrix.run(scenario: scenario, killing: .positions(1..<4)) { _, labels in Self.exactlyOnce(["a", "b"], labels) }

        // Assert
        #expect(report.findings.map(\.description) == [])
        #expect(report.imaged.map(\.text) == ["store.beforeCommit#1", "store.afterCommit#1", "probe.afterWrite(1)#1"])
    }

    /// A recovery that writes every label again duplicates whatever the operation committed: the oracle's violation
    /// is reported for exactly the cases whose operation committed something before it died.
    @Test func recoveryThatRepeatsCommittedWritesFailsWhereSomethingWasCommitted() async throws {
        // Arrange
        let scenario = ProbeWrites(labels: ["a", "b"], recovery: .writesEverythingAgain)

        // Act
        let report = try await CrashMatrix.run(scenario: scenario) { _, labels in Self.exactlyOnce(["a", "b"], labels) }

        // Assert
        let violated = report.findings.compactMap { finding -> String? in
            guard case .oracleViolated(let step, _) = finding else {
                return nil
            }
            return step.description
        }
        #expect(violated == Self.repeatingViolations)
        #expect(report.findings.count == violated.count)
    }

    /// The imaged matrix finds the same violations as the killing one: each image holds what a kill at its boundary
    /// leaves, so the cases whose operation committed something before the boundary are exactly the violated ones.
    @Test func imagedMatrixReportsTheViolationsOfTheCasesThatCommittedBeforeTheirBoundary() async throws {
        // Arrange
        let scenario = ProbeWrites(labels: ["a", "b"], recovery: .writesEverythingAgain, surviving: .underTheRoot)

        // Act
        let report = try await CrashMatrix.run(scenario: scenario) { _, labels in Self.exactlyOnce(["a", "b"], labels) }

        // Assert
        let violated = report.findings.compactMap { finding -> String? in
            guard case .oracleViolated(let step, _) = finding else {
                return nil
            }
            return step.description
        }
        #expect(violated == Self.repeatingViolations)
        #expect(report.findings.count == violated.count)
    }

    /// A scenario whose declared point is reached from a detached task, which does not inherit the scope, fails the
    /// matrix naming that point: no kill could ever happen there.
    @Test func declaredPointReachedFromADetachedTaskFailsTheMatrixNamingIt() async throws {
        // Arrange
        let scenario = DetachedPoint()

        // Act
        let report = try await CrashMatrix.run(scenario: scenario) { _, _ in [] }

        // Assert
        #expect(report.findings == [.namedPointNotReached("probe.detached")])
        #expect(report.boundaries.isEmpty)
    }

    /// An operation that writes one more label on its second run makes the two dry runs differ, and the matrix stops
    /// there instead of killing at boundaries that do not repeat.
    @Test func dryRunsThatDifferFailTheMatrixBeforeAnyKill() async throws {
        // Arrange
        let scenario = ProbeWrites(labels: ["a"], recovery: .writesWhatIsMissing, extraLabelOnRun: 2)

        // Act
        let report = try await CrashMatrix.run(scenario: scenario) { _, _ in [] }

        // Assert
        #expect(report.findings == [
            .dryRunsDiffer(
                first: ["lease.afterBump#1", "store.beforeCommit#1", "store.afterCommit#1", "probe.afterWrite(1)#1"],
                second: [
                    "lease.afterBump#1", "store.beforeCommit#1", "store.afterCommit#1", "probe.afterWrite(1)#1",
                    "store.beforeCommit#2", "store.afterCommit#2", "probe.afterWrite(2)#2",
                ])
        ])
        #expect(report.cases.map(\.description) == ["uninterrupted"])
    }

    /// An operation that stops writing its second label after the dry runs never reaches the second label's
    /// boundaries when the matrix kills there: each such kill is reported as missed, with the run surviving.
    @Test func aKillThatNeverFiresAtItsBoundaryIsReportedAsMissed() async throws {
        // Arrange
        let scenario = ProbeWrites(labels: ["a", "b"], recovery: .writesWhatIsMissing, lastLabelUntilRun: 2)

        // Act
        let report = try await CrashMatrix.run(scenario: scenario) { _, _ in [] }

        // Assert
        #expect(report.findings.map(\.description) == [
            "kill at store.beforeCommit#2 did not fire exactly there: survived",
            "kill at store.afterCommit#2 did not fire exactly there: survived",
            "kill at probe.afterWrite(2)#2 did not fire exactly there: survived",
        ])
    }

    /// A commit to the world's store from a detached task is an out-of-scope fault of the run that made it: both dry
    /// runs record it (the kill at the acquisition's bump stops the operation before it commits).
    @Test func aCommitUnderTheRootFromOutsideTheScopeIsAFinding() async throws {
        // Arrange
        let scenario = DetachedCommit()

        // Act
        let report = try await CrashMatrix.run(scenario: scenario) { _, _ in [] }

        // Assert
        let steps = report.findings.compactMap { finding -> String? in
            guard case .outOfScopeFault(let step, .unscopedReach(let point)) = finding else {
                return nil
            }
            return "\(step): \(point.name)"
        }
        #expect(steps == ["dry run 1: store.beforeCommit", "dry run 2: store.beforeCommit"])
        #expect(report.boundaries.map(\.text) == ["lease.afterBump#1"])
        #expect(report.findings.count == steps.count)
    }

    /// The cases of two probe writes with a resuming recovery, in the order the matrix judges them.
    private static let resumingCases = [
        "uninterrupted",
        "killed at lease.afterBump#1", "killed at lease.afterBump#1, then in recovery at lease.afterBump#1",
        "killed at store.beforeCommit#1", "killed at store.beforeCommit#1, then in recovery at store.beforeCommit#1",
        "killed at store.afterCommit#1", "killed at store.afterCommit#1, then in recovery at store.afterCommit#1",
        "killed at probe.afterWrite(1)#1",
        "killed at store.beforeCommit#2", "killed at store.beforeCommit#2, then in recovery at store.beforeCommit#1",
        "killed at store.afterCommit#2",
        "killed at probe.afterWrite(2)#2",
    ]

    /// The cases a recovery that writes every label again violates: every one whose operation committed a label.
    private static let repeatingViolations = [
        "uninterrupted",
        "killed at store.afterCommit#1", "killed at store.afterCommit#1, then in recovery at store.afterCommit#1",
        "killed at probe.afterWrite(1)#1",
        "killed at store.beforeCommit#2", "killed at store.beforeCommit#2, then in recovery at store.beforeCommit#1",
        "killed at store.afterCommit#2", "killed at store.afterCommit#2, then in recovery at store.afterCommit#1",
        "killed at probe.afterWrite(2)#2",
    ]

    /// The oracle of the probe scenarios: every expected label exactly once, nothing else.
    private static func exactlyOnce(_ expected: [String], _ labels: [String]) -> [String] {
        labels.sorted() == expected.sorted() ? [] : ["labels \(labels), expected each of \(expected) once"]
    }
}

/// Writes probe labels, one transaction each, reaching `probe.afterWrite(k)` after the k-th; the recovery writes what
/// is missing or, as a defect, everything again.
private struct ProbeWrites: CrashScenario {
    /// The labels the operation writes.
    let labels: [String]
    /// What the recovery writes.
    let recovery: ProbeRecovery
    /// The operation run (counting from 1) from which one more label is written, to make runs differ; none by default.
    let extraLabelOnRun: Int?
    /// The last operation run that writes the last label; later runs leave it out. Every run by default.
    let lastLabelUntilRun: Int?
    /// Where the scenario says its surviving state lies (the store alone, so `underTheRoot` is true of it).
    let survivingState: CrashSurvivingState
    /// Operation runs so far.
    private let runs = RunCounter()
    /// Recoveries so far.
    private let recovered = RunCounter()

    /// A scenario writing `labels` and recovering by `recovery`.
    init(
        labels: [String], recovery: ProbeRecovery, extraLabelOnRun: Int? = nil, lastLabelUntilRun: Int? = nil,
        surviving: CrashSurvivingState = .outsideTheRoot
    ) {
        self.labels = labels
        self.recovery = recovery
        self.extraLabelOnRun = extraLabelOnRun
        self.lastLabelUntilRun = lastLabelUntilRun
        survivingState = surviving
    }

    /// How many times the matrix ran the operation.
    var operationRuns: Int {
        runs.count
    }

    /// How many times the matrix ran the recovery.
    var recoveries: Int {
        recovered.count
    }

    /// The probe points are declared.
    var namedPoints: [String] { ["probe.afterWrite"] }

    /// Creates the account store.
    func seed(_ root: URL) async throws {
        _ = try StoreFixture(rootURL: root)
    }

    /// Writes the labels this run writes.
    func operate(_ process: CrashProcess) async throws {
        let run = runs.next()
        var written = labels
        if let lastLabelUntilRun, run > lastLabelUntilRun {
            written.removeLast()
        }
        if run == extraLabelOnRun {
            written.append("extra")
        }
        let fixture = try StoreFixture(rootURL: process.incarnation.root, creation: .useExisting)
        let writer = try await fixture.writer(checkpoints: .manual)
        process.onEnd { await writer.release() }
        for (index, label) in written.enumerated() {
            try await writer.insertProbe(label: label)
            if CrashPoint("probe.afterWrite", index: index + 1).reach() == .fail {
                throw ProbeFailure.injected
            }
        }
    }

    /// Writes the missing labels (or every label again) and reports the labels stored.
    func recover(_ process: CrashProcess) async throws -> [String] {
        _ = recovered.next()
        let fixture = try StoreFixture(rootURL: process.incarnation.root, creation: .useExisting)
        let writer = try await fixture.writer(checkpoints: .manual)
        process.onEnd { await writer.release() }
        let present = try await fixture.labels()
        for label in labels where recovery == .writesEverythingAgain || !present.contains(label) {
            try await writer.insertProbe(label: label)
        }
        return try await fixture.labels()
    }
}

/// Counts the runs of one step of a scenario (its operation or its recovery), which the matrix calls one after another.
private final class RunCounter: Sendable {
    /// Runs so far.
    private let runs = Mutex(0)

    /// The runs so far.
    var count: Int {
        runs.withLock { $0 }
    }

    /// The number of the run starting now, counting from 1.
    func next() -> Int {
        runs.withLock { count in
            count += 1
            return count
        }
    }
}

/// How a `ProbeWrites` recovery resumes.
private enum ProbeRecovery {
    /// It writes only the labels that are not stored.
    case writesWhatIsMissing
    /// It writes every label again (a recovery that is not idempotent).
    case writesEverythingAgain
}

/// Reaches its declared point from a detached task, which loses the scope.
private struct DetachedPoint: CrashScenario {
    /// The point reached off the scope.
    var namedPoints: [String] { ["probe.detached"] }

    /// Nothing to seed.
    func seed(_ root: URL) async throws {}

    /// Reaches the point from a detached task.
    func operate(_ process: CrashProcess) async throws {
        _ = await Task.detached { CrashPoint("probe.detached").reach() }.value
    }

    /// Nothing to recover.
    func recover(_ process: CrashProcess) async throws {}
}

/// Commits to the world's store from a detached task after acquiring it in the scope.
private struct DetachedCommit: CrashScenario {
    /// No named points.
    var namedPoints: [String] { [] }

    /// Creates the account store.
    func seed(_ root: URL) async throws {
        _ = try StoreFixture(rootURL: root)
    }

    /// Acquires the store in the scope, then commits from a detached task.
    func operate(_ process: CrashProcess) async throws {
        let fixture = try StoreFixture(rootURL: process.incarnation.root, creation: .useExisting)
        let writer = try await fixture.writer(checkpoints: .manual)
        process.onEnd { await writer.release() }
        _ = try await Task.detached { try await writer.insertProbe(label: "detached") }.value
    }

    /// Nothing to recover.
    func recover(_ process: CrashProcess) async throws {}
}

/// The failure a probe scenario throws at an injected point.
private enum ProbeFailure: Error {
    /// A crash point answered `fail`.
    case injected
}
