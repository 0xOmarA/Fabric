package import FabricCore
package import FabricTestScratch
package import Foundation

/// An operation a crash matrix kills at every boundary, and how its successor recovers (docs/TESTING.md "Crash
/// injection", CR-W13-32).
///
/// The operation and the recovery step their components through seams on injected clocks (a sync pass, a drain, a
/// job chunk) and never run free loops or real-time waits, so the boundaries they reach are the same on every run.
package protocol CrashScenario: Sendable {
    /// What the recovery reports for the oracle.
    associatedtype Observation: Sendable
    /// Why seeding, the operation or the recovery failed.
    associatedtype Failure: Error

    /// The names of the named points the operation must reach (`sync.afterSegment`, not `store.beforeCommit`). A
    /// named point carries no file, so a task that lost the scope reaches it unseen; declaring it makes the matrix
    /// fail instead of silently never killing there.
    var namedPoints: [String] { get }

    /// Builds the state before the operation in the empty folder `root`, once per matrix, closing everything it
    /// opened before it returns.
    func seed(_ root: URL) async throws(Failure)

    /// The operation under test, in an incarnation of the world over the seeded root.
    func operate(_ process: CrashProcess) async throws(Failure)

    /// What the next process does after a kill: recovers to quiescence and reports what the oracle judges.
    func recover(_ process: CrashProcess) async throws(Failure) -> Observation
}

/// Kills an operation at every boundary it reaches, once and twice, and judges what each successor recovers (DC 20.3,
/// docs/TESTING.md "Crash injection").
///
/// The scenario's root is seeded once. Two dry runs of the operation on clones of the seed, in counting scopes, list
/// its boundaries: every crash point it reaches, named or generic, with its ordinal in the world (`name#k`). The first
/// dry run is also recovered and judged as the uninterrupted case. Then, for each boundary, a fresh clone of the seed
/// runs the operation with a `halt` there, the successor recovers and the oracle judges it; and again with the
/// successor itself halted at its first boundary of the same name and a third incarnation recovering (a crash during
/// recovery). Every case runs at the same absolute root path, so store boundaries name the same files in every run.
///
/// The report's findings are empty when the matrix holds. It finds: dry runs that differ (the boundary list is not
/// deterministic, so the kills would not mean anything); a declared named point missing from the list (the scope did
/// not reach the task that reaches it); a kill that did not fire at exactly its boundary; an out-of-scope fault of
/// any incarnation; a dry run or recovery that failed; and every violation the oracle names.
///
/// ```swift
/// let report = try await CrashMatrix.run(scenario: ThreeWrites()) { _, labels in
///     labels == ["a", "b", "c"] ? [] : ["labels \(labels)"]
/// }
/// #expect(report.findings == [])
/// ```
package enum CrashMatrix {
    /// Runs the matrix of `scenario` in a new folder of the test's scratch scope, judging every recovery with
    /// `oracle`, which returns the violations it sees (none when the recovered state is right).
    package static func run<Scenario: CrashScenario>(
        scenario: Scenario, oracle: @escaping @Sendable (CrashMatrixCase, Scenario.Observation) -> [String]
    ) async throws(CrashMatrixFailure<Scenario.Failure>) -> CrashMatrixReport {
        let matrix = try await MatrixFolders<Scenario.Failure>.seeded(by: scenario)
        var findings: [CrashMatrixFinding] = []
        var cases: [CrashMatrixCase] = []

        let first = try await dryRun(scenario, step: .dryRun(1), in: matrix, findings: &findings)
        let observed = try await recovery(scenario, after: .uninterrupted, rules: [], in: matrix, findings: &findings)
        if case .observed(let observation) = observed {
            cases.append(.uninterrupted)
            findings += oracle(.uninterrupted, observation).map { .oracleViolated(.uninterrupted, $0) }
        }
        let second = try await dryRun(scenario, step: .dryRun(2), in: matrix, findings: &findings)
        guard first == second else {
            findings.append(.dryRunsDiffer(first: first.map(\.text), second: second.map(\.text)))
            return CrashMatrixReport(boundaries: first, cases: cases, findings: findings)
        }
        let reached = Set(first.map(\.point.name))
        findings += scenario.namedPoints.filter { !reached.contains($0) }.map(CrashMatrixFinding.namedPointNotReached)

        for boundary in first {
            let once = CrashMatrixCase.killed(boundary)
            guard try await killedOperation(scenario, at: boundary, in: matrix, findings: &findings) else {
                continue
            }
            let recovered = try await recovery(scenario, after: once, rules: [], in: matrix, findings: &findings)
            if case .observed(let observation) = recovered {
                cases.append(once)
                findings += oracle(once, observation).map { .oracleViolated(once, $0) }
            }
            guard try await killedOperation(scenario, at: boundary, in: matrix, findings: &findings) else {
                continue
            }
            let again = [CrashScopeRule(name: boundary.point.name, match: .occurrence(1), action: .halt)]
            switch try await recovery(scenario, after: once, rules: again, in: matrix, findings: &findings) {
            case .killedAt(let second):
                let twice = CrashMatrixCase.killedTwice(boundary, then: second)
                let recovered = try await recovery(scenario, after: twice, rules: [], in: matrix, findings: &findings)
                if case .observed(let observation) = recovered {
                    cases.append(twice)
                    findings += oracle(twice, observation).map { .oracleViolated(twice, $0) }
                }
            case .observed, .failed:
                break
            }
        }
        return CrashMatrixReport(boundaries: first, cases: cases, findings: findings)
    }

    /// A dry run of the operation on a fresh clone of the seed: its boundaries, with its failure and faults recorded.
    private static func dryRun<Scenario: CrashScenario>(
        _ scenario: Scenario, step: CrashMatrixStep, in matrix: MatrixFolders<Scenario.Failure>, findings: inout [CrashMatrixFinding]
    ) async throws(CrashMatrixFailure<Scenario.Failure>) -> [CrashBoundary] {
        let world = try matrix.freshWorld()
        let run = try await Self.run(world) { process throws(Scenario.Failure) in try await scenario.operate(process) }
        findings += run.faults.map { .outOfScopeFault(step, $0) }
        if case .failure(let failure) = run.outcome {
            findings.append(.stepFailed(step, String(describing: failure)))
        }
        return run.boundaries
    }

    /// The operation on a fresh clone of the seed, killed at `boundary`; false (with a finding) when it did not die
    /// exactly there.
    private static func killedOperation<Scenario: CrashScenario>(
        _ scenario: Scenario, at boundary: CrashBoundary, in matrix: MatrixFolders<Scenario.Failure>,
        findings: inout [CrashMatrixFinding]
    ) async throws(CrashMatrixFailure<Scenario.Failure>) -> Bool {
        let world = try matrix.freshWorld()
        let rule = CrashScopeRule(name: boundary.point.name, match: .occurrence(boundary.occurrence), action: .halt)
        let run = try await Self.run(world, rules: [rule]) { process throws(Scenario.Failure) in
            try await scenario.operate(process)
        }
        findings += run.faults.map { .outOfScopeFault(.operation(.killed(boundary)), $0) }
        guard run.end == .killed(boundary) else {
            findings.append(.killMissed(boundary, run.end))
            return false
        }
        return true
    }

    /// A recovery of the world as the last run left it, arming `rules`: what it observed, where a rule killed it, or
    /// that it failed (with a finding).
    private static func recovery<Scenario: CrashScenario>(
        _ scenario: Scenario, after step: CrashMatrixCase, rules: [CrashScopeRule], in matrix: MatrixFolders<Scenario.Failure>,
        findings: inout [CrashMatrixFinding]
    ) async throws(CrashMatrixFailure<Scenario.Failure>) -> RecoveryEnd<Scenario.Observation> {
        let world = try matrix.currentWorld()
        let run = try await Self.run(world, rules: rules) { process throws(Scenario.Failure) in
            try await scenario.recover(process)
        }
        findings += run.faults.map { .outOfScopeFault(.recovery(step), $0) }
        if case .killed(let boundary) = run.end {
            return .killedAt(boundary)
        }
        switch run.outcome {
        case .success(let observation):
            return .observed(observation)
        case .failure(let failure):
            findings.append(.stepFailed(.recovery(step), String(describing: failure)))
            return .failed
        }
    }

    /// One incarnation of `world`, with world failures as matrix failures.
    private static func run<Value: Sendable, Failure: Error>(
        _ world: CrashWorld, rules: [CrashScopeRule] = [],
        _ body: @escaping @Sendable (CrashProcess) async throws(Failure) -> Value
    ) async throws(CrashMatrixFailure<Failure>) -> CrashRun<Value, Failure> {
        do {
            return try await world.run(rules: rules, body)
        } catch {
            throw .world(error)
        }
    }
}

/// What a crash matrix ran and found.
package struct CrashMatrixReport: Sendable {
    /// The boundaries of the operation, in the order the dry runs reached them.
    package let boundaries: [CrashBoundary]
    /// The cases whose recovery the oracle judged.
    package let cases: [CrashMatrixCase]
    /// Everything that makes the matrix fail; empty when it holds.
    package let findings: [CrashMatrixFinding]
}

/// One recovered state the oracle judges.
package enum CrashMatrixCase: Sendable, Hashable, CustomStringConvertible {
    /// The operation ran to its end, then the recovery.
    case uninterrupted
    /// The operation was killed at the boundary, then the successor recovered.
    case killed(CrashBoundary)
    /// The operation was killed at the first boundary, the successor at the second (its first boundary of the same
    /// name), then a third incarnation recovered.
    case killedTwice(CrashBoundary, then: CrashBoundary)

    /// The case as a matrix report names it.
    package var description: String {
        switch self {
        case .uninterrupted: "uninterrupted"
        case .killed(let boundary): "killed at \(boundary.text)"
        case .killedTwice(let first, let second): "killed at \(first.text), then in recovery at \(second.text)"
        }
    }
}

/// Which run of a matrix a finding is about.
package enum CrashMatrixStep: Sendable, Hashable, CustomStringConvertible {
    /// The first or second dry run of the operation.
    case dryRun(Int)
    /// The operation of a case, killed.
    case operation(CrashMatrixCase)
    /// A recovery following the case.
    case recovery(CrashMatrixCase)

    /// The step as a matrix report names it.
    package var description: String {
        switch self {
        case .dryRun(let number): "dry run \(number)"
        case .operation(let step): "operation (\(step))"
        case .recovery(let step): "recovery after \(step)"
        }
    }
}

/// Something that makes a crash matrix fail.
package enum CrashMatrixFinding: Sendable, Hashable, CustomStringConvertible {
    /// The two dry runs reached different boundaries (as `name#k` texts): the operation is not deterministic.
    case dryRunsDiffer(first: [String], second: [String])
    /// A named point the scenario declares is missing from the boundaries: the task reaching it lost the scope.
    case namedPointNotReached(String)
    /// The kill aimed at the boundary did not fire there exactly once: the run survived or died elsewhere.
    case killMissed(CrashBoundary, CrashRunEnd)
    /// An incarnation recorded an out-of-scope reach of a store boundary under the root.
    case outOfScopeFault(CrashMatrixStep, CrashScopeFault)
    /// A dry run or a recovery threw (described).
    case stepFailed(CrashMatrixStep, String)
    /// The oracle saw a violation in the recovered state of the case.
    case oracleViolated(CrashMatrixCase, String)

    /// The finding as a test failure prints it.
    package var description: String {
        switch self {
        case .dryRunsDiffer(let first, let second): "dry runs differ: \(first) vs \(second)"
        case .namedPointNotReached(let name): "declared point \(name) was not reached in the scope"
        case .killMissed(let boundary, let end): "kill at \(boundary.text) did not fire exactly there: \(end)"
        case .outOfScopeFault(let step, let fault): "\(step): out-of-scope fault \(fault)"
        case .stepFailed(let step, let failure): "\(step) failed: \(failure)"
        case .oracleViolated(let step, let violation): "\(step): \(violation)"
        }
    }
}

/// Why a crash matrix could not run at all.
package enum CrashMatrixFailure<ScenarioFailure: Error>: Error {
    /// The test's scratch folder could not be claimed.
    case scratch(ScratchFailure)
    /// The scenario's seeding failed.
    case seed(ScenarioFailure)
    /// A crash world could not run.
    case world(CrashWorldFailure)
    /// Copying or deleting a folder of the matrix failed.
    case fileSystem(path: String, reason: String)
}

/// How a recovery ended.
private enum RecoveryEnd<Observation: Sendable> {
    /// It returned this observation.
    case observed(Observation)
    /// A `halt` rule killed it at this boundary.
    case killedAt(CrashBoundary)
    /// It threw.
    case failed
}

/// The folders of one matrix: the seed, and the world path every case runs on; `Failure` is the scenario's.
private struct MatrixFolders<Failure: Error> {
    /// The seeded state, never opened after seeding.
    let seed: URL
    /// The path every case's world runs on.
    let world: URL

    /// Seeds `scenario` at the world path, so whatever the seed stores about its own location names the path every
    /// case runs on, then moves it aside as the seed.
    static func seeded<Scenario: CrashScenario>(by scenario: Scenario) async throws(CrashMatrixFailure<Failure>)
        -> MatrixFolders where Scenario.Failure == Failure
    {
        let folder: URL
        do {
            folder = try TestScratch.newFolder(named: "crash-matrix")
        } catch {
            throw .scratch(error)
        }
        let folders = MatrixFolders(
            seed: folder.appending(path: "seed", directoryHint: .isDirectory),
            world: folder.appending(path: "world", directoryHint: .isDirectory))
        try folders.fileSystem { try FileManager.default.createDirectory(at: folders.world, withIntermediateDirectories: false) }
        do {
            try await scenario.seed(folders.world)
        } catch {
            throw .seed(error)
        }
        try folders.fileSystem { try FileManager.default.moveItem(at: folders.world, to: folders.seed) }
        return folders
    }

    /// A world over a fresh clone of the seed at the world path; the clone leaves out `-shm` and `.lock` files, as
    /// a successor after a kill finds the files.
    func freshWorld() throws(CrashMatrixFailure<Failure>) -> CrashWorld {
        let manager = FileManager.default
        try fileSystem {
            if manager.fileExists(atPath: world.path(percentEncoded: false)) {
                try manager.removeItem(at: world)
            }
            try manager.copyItem(at: seed, to: world)
            if let walker = manager.enumerator(at: world, includingPropertiesForKeys: nil) {
                for case let file as URL in walker
                where file.pathExtension == "lock" || file.lastPathComponent.hasSuffix("-shm") {
                    try manager.removeItem(at: file)
                }
            }
        }
        return try currentWorld()
    }

    /// A world over the world path as the last run left it.
    func currentWorld() throws(CrashMatrixFailure<Failure>) -> CrashWorld {
        do {
            return try CrashWorld(root: world)
        } catch {
            throw .world(error)
        }
    }

    /// Runs a file-system step, reporting a failure with the matrix folder.
    private func fileSystem(_ step: () throws -> Void) throws(CrashMatrixFailure<Failure>) {
        do {
            try step()
        } catch {
            throw .fileSystem(path: world.deletingLastPathComponent().path(percentEncoded: false), reason: String(describing: error))
        }
    }
}
