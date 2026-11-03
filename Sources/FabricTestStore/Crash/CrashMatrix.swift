package import FabricCore
package import FabricTestScratch
package import Foundation
internal import FabricSQLite
internal import Synchronization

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

    /// Where the state that outlives an incarnation lies, which decides how the matrix reaches each kill (defaults to
    /// `outsideTheRoot`, which is always sound).
    var survivingState: CrashSurvivingState { get }
}

extension CrashScenario {
    /// Every kill re-runs the operation to its boundary unless the scenario says all it keeps lies under the root.
    package var survivingState: CrashSurvivingState { .outsideTheRoot }
}

/// Where a crash scenario keeps what outlives an incarnation (CR-W13-65).
///
/// A kill leaves the clone of the root plus whatever doubles outside it (a `MemoryKeychain`, a `MemoryHomeserver`
/// that every incarnation shares) hold at that instant. When nothing lies outside the root, a copy of the root taken
/// at a boundary of a run that goes on is exactly what a kill there leaves, so the matrix needs one run of the
/// operation for all its kills instead of one per kill.
package enum CrashSurvivingState: Sendable, Hashable {
    /// Some of it lies in doubles shared by incarnations, outside the root: each kill re-runs the operation, killed
    /// at its boundary, so those doubles hold what they held at that instant.
    case outsideTheRoot
    /// All of it lies in files under the root (every double is the incarnation's own, or keeps its state in a file
    /// under the root): one run of the operation images the root at every boundary, and each successor starts from
    /// the image of its boundary.
    case underTheRoot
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
/// A scenario whose surviving state lies under the root (`CrashSurvivingState.underTheRoot`) gets the same cases from
/// fewer runs: its second dry run images the root at every boundary (an `observe` rule copying it as a `halt` would,
/// while the run goes on), each successor starts from its boundary's image and images itself at its first boundary of
/// the same name, and the third incarnation starts from that image. The operation then runs twice in all, not twice
/// per boundary, and no recovery runs only to be killed (CR-W13-65).
///
/// The report's findings are empty when the matrix holds. It finds: dry runs that differ (the boundary list is not
/// deterministic, so the kills would not mean anything); a declared named point missing from the list (the scope did
/// not reach the task that reaches it); a kill that did not fire at exactly its boundary, or an image that was not
/// taken there; an out-of-scope fault of any incarnation; a dry run or recovery that failed; and every violation the
/// oracle names.
///
/// ```swift
/// let report = try await CrashMatrix.run(scenario: ThreeWrites()) { _, labels in
///     labels == ["a", "b", "c"] ? [] : ["labels \(labels)"]
/// }
/// #expect(report.findings == [])
/// ```
package enum CrashMatrix {
    /// Runs the matrix of `scenario` in a new folder of the test's scratch scope, killing at the boundaries `killing`
    /// selects (every one unless given) and judging every recovery with `oracle`, which returns the violations it sees
    /// (none when the recovered state is right). The dry runs and the declared-point check cover every boundary
    /// whatever the selection, so a test split by point family still fails on a lost scope or a nondeterministic run.
    package static func run<Scenario: CrashScenario>(
        scenario: Scenario, killing selection: CrashBoundarySelection = .every,
        oracle: @escaping @Sendable (CrashMatrixCase, Scenario.Observation) -> [String]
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
        let reached = Set(first.map(\.point.name))
        let killed = selection.selected(from: first)
        let images: ImageShelf?
        let second: [CrashBoundary]
        switch scenario.survivingState {
        case .outsideTheRoot:
            images = nil
            second = try await dryRun(scenario, step: .dryRun(2), in: matrix, findings: &findings)
        case .underTheRoot:
            let shelf = ImageShelf(folder: try matrix.shelf("dry-run"))
            images = shelf
            second = try await dryRun(
                scenario, step: .dryRun(2), in: matrix, imaging: killed, on: shelf, findings: &findings)
        }
        guard first == second else {
            findings.append(.dryRunsDiffer(first: first.map(\.text), second: second.map(\.text)))
            return CrashMatrixReport(boundaries: first, cases: cases, findings: findings, imaged: images?.taken.map(\.boundary) ?? [])
        }
        findings += scenario.namedPoints.filter { !reached.contains($0) }.map(CrashMatrixFinding.namedPointNotReached)
        if let images {
            cases += try await imagedCases(scenario, at: killed, from: images, in: matrix, oracle: oracle, findings: &findings)
            return CrashMatrixReport(boundaries: first, cases: cases, findings: findings, imaged: images.taken.map(\.boundary))
        }

        for boundary in killed {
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
        return CrashMatrixReport(boundaries: first, cases: cases, findings: findings, imaged: [])
    }

    /// A dry run of the operation on a fresh clone of the seed: its boundaries, with its failure and faults recorded.
    /// With a shelf, the reach of each boundary in `imaging` (its name at its occurrence) copies the root onto it as a
    /// kill there would leave it; no other boundary is imaged, so a case that selects a few boundaries copies and
    /// compares the root only there (CR-CRYPTO).
    private static func dryRun<Scenario: CrashScenario>(
        _ scenario: Scenario, step: CrashMatrixStep, in matrix: MatrixFolders<Scenario.Failure>, imaging: [CrashBoundary] = [], on shelf: ImageShelf? = nil,
        findings: inout [CrashMatrixFinding]
    ) async throws(CrashMatrixFailure<Scenario.Failure>) -> [CrashBoundary] {
        let world = try matrix.freshWorld()
        let run = try await Self.run(world) { process throws(Scenario.Failure) in
            shelf?.arm(at: imaging, in: process)
            try await scenario.operate(process)
        }
        findings += run.faults.map { .outOfScopeFault(step, $0) }
        if case .failure(let failure) = run.outcome {
            findings.append(.stepFailed(step, String(describing: failure)))
        }
        return run.boundaries
    }

    /// The cases of every boundary from the images of one run (`CrashSurvivingState.underTheRoot`). Boundaries with
    /// no write between them share one image, and equal images give equal successors, so consecutive boundaries
    /// sharing an image share one successor: it starts from the image and images itself at its first boundary of
    /// each name among them (their killed-once cases are its observation), and each distinct image it takes is
    /// recovered by one third incarnation (the killed-twice cases of the boundaries whose name led there). Cases are
    /// listed per boundary, once then twice, as the killing matrix lists them.
    private static func imagedCases<Scenario: CrashScenario>(
        _ scenario: Scenario, at boundaries: [CrashBoundary], from images: ImageShelf, in matrix: MatrixFolders<Scenario.Failure>,
        oracle: @Sendable (CrashMatrixCase, Scenario.Observation) -> [String], findings: inout [CrashMatrixFinding]
    ) async throws(CrashMatrixFailure<Scenario.Failure>) -> [CrashMatrixCase] {
        var cases: [CrashMatrixCase] = []
        for (index, group) in matrix.groups(boundaries, on: images, findings: &findings).enumerated() {
            let once = CrashMatrixCase.killed(group.boundaries[0])
            try matrix.restore(group.image)
            let again = ImageShelf(folder: try matrix.shelf("successor-\(index + 1)"))
            let world = try matrix.currentWorld()
            let run = try await Self.run(world) { process throws(Scenario.Failure) in
                again.arm(Set(group.boundaries.map(\.point.name)), match: .occurrence(1), in: process)
                return try await scenario.recover(process)
            }
            findings += run.faults.map { .outOfScopeFault(.recovery(once), $0) }
            if case .failure(let failure) = run.outcome {
                findings.append(.stepFailed(.recovery(once), String(describing: failure)))
            }
            var thirds: [String: ThirdIncarnation<Scenario.Observation>] = [:]
            for second in matrix.groups(again.taken.map(\.boundary), on: again, findings: &findings) {
                let leading = group.boundaries.first { $0.point.name == second.boundaries[0].point.name } ?? group.boundaries[0]
                let twice = CrashMatrixCase.killedTwice(leading, then: second.boundaries[0])
                try matrix.restore(second.image)
                let end = try await recovery(scenario, after: twice, rules: [], in: matrix, findings: &findings)
                for boundary in second.boundaries {
                    thirds[boundary.point.name] = ThirdIncarnation(boundary: boundary, end: end)
                }
            }
            for boundary in group.boundaries {
                if case .success(let observation) = run.outcome {
                    let killed = CrashMatrixCase.killed(boundary)
                    cases.append(killed)
                    findings += oracle(killed, observation).map { .oracleViolated(killed, $0) }
                }
                if let third = thirds[boundary.point.name], case .observed(let observation) = third.end {
                    let twice = CrashMatrixCase.killedTwice(boundary, then: third.boundary)
                    cases.append(twice)
                    findings += oracle(twice, observation).map { .oracleViolated(twice, $0) }
                }
            }
        }
        return cases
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

/// Which boundaries of an operation a crash matrix kills at (CR-W13-76).
///
/// A matrix over a long operation kills at every boundary by default. A test that would run past its time target that
/// way splits the matrix into cases, each selecting some boundaries, which together select every boundary the
/// operation reaches (the test checks the union against `CrashMatrixReport.boundaries`, which always lists them all).
/// The cost of a case is its successors and third incarnations, one per distinct root image among its boundaries and
/// their successors' first boundaries of the same names; a case that selects one stretch between two commits by
/// position images the root once, where a case per point name images every stretch again.
package enum CrashBoundarySelection: Sendable, Hashable {
    /// Every boundary the operation reaches.
    case every
    /// The boundaries whose point name is one of these.
    case named(Set<String>)
    /// The boundaries at these positions of the dry runs' list (0 for the first boundary reached).
    case positions(Range<Int>)

    /// The boundaries of `boundaries`, the dry runs' list, the matrix kills at.
    func selected(from boundaries: [CrashBoundary]) -> [CrashBoundary] {
        switch self {
        case .every:
            return boundaries
        case .named(let names):
            return boundaries.filter { names.contains($0.point.name) }
        case .positions(let positions):
            return Array(boundaries.indices.filter(positions.contains).map { boundaries[$0] })
        }
    }
}

/// What a crash matrix ran and found.
package struct CrashMatrixReport: Sendable {
    /// The boundaries of the operation, in the order the dry runs reached them, the ones the matrix did not select
    /// included.
    package let boundaries: [CrashBoundary]
    /// The cases whose recovery the oracle judged.
    package let cases: [CrashMatrixCase]
    /// Everything that makes the matrix fail; empty when it holds.
    package let findings: [CrashMatrixFinding]
    /// The boundaries at which the imaging dry run copied the root or found it unchanged since the last copy, in reach
    /// order: exactly the selected ones (`CrashSurvivingState.underTheRoot`); none for a killing matrix. Each costs a
    /// file-by-file comparison of the root and often a copy, so the count is the matrix's work.
    package let imaged: [CrashBoundary]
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
    /// The image a case starts from was not taken (described: the run never imaged its boundary, or the copy failed).
    case imageMissed(CrashMatrixCase, String)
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
        case .imageMissed(let step, let reason): "no image for the case \(step): \(reason)"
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
    /// Where imaging runs put the roots they copy, each in a folder of its own.
    let images: URL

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
            world: folder.appending(path: "world", directoryHint: .isDirectory),
            images: folder.appending(path: "images", directoryHint: .isDirectory))
        try folders.fileSystem {
            try FileManager.default.createDirectory(at: folders.world, withIntermediateDirectories: false)
            try FileManager.default.createDirectory(at: folders.images, withIntermediateDirectories: false)
        }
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

    /// The images of `boundaries` on `shelf`, in order, with consecutive boundaries that share an image (nothing was
    /// written between them) in one group: equal roots give equal successors. A boundary without an image is a
    /// finding and starts no group.
    func groups(
        _ boundaries: [CrashBoundary], on shelf: ImageShelf, findings: inout [CrashMatrixFinding]
    ) -> [ImageGroup] {
        var groups: [ImageGroup] = []
        var previous: ImageGroup?
        for boundary in boundaries {
            switch shelf.image(at: boundary) {
            case .failure(let miss):
                findings.append(.imageMissed(.killed(boundary), miss.description))
                if let previous {
                    groups.append(previous)
                }
                previous = nil
            case .success(let image):
                if let group = previous, group.image == image {
                    previous = ImageGroup(image: image, boundaries: group.boundaries + [boundary])
                } else {
                    if let previous {
                        groups.append(previous)
                    }
                    previous = ImageGroup(image: image, boundaries: [boundary])
                }
            }
        }
        if let previous {
            groups.append(previous)
        }
        return groups
    }

    /// A new empty folder of its own under `images` for the shelf named `name`: a shelf numbers its images from 1, and
    /// an image a selected matrix never restores stays where it was taken, so shelves never share a folder.
    func shelf(_ name: String) throws(CrashMatrixFailure<Failure>) -> URL {
        let folder = images.appending(path: name, directoryHint: .isDirectory)
        try fileSystem { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false) }
        return folder
    }

    /// Moves `image` into the world path, replacing what the last run left. Each image starts one successor, so it is
    /// moved, not copied.
    func restore(_ image: URL) throws(CrashMatrixFailure<Failure>) {
        let manager = FileManager.default
        try fileSystem {
            if manager.fileExists(atPath: world.path(percentEncoded: false)) {
                try manager.removeItem(at: world)
            }
            try manager.moveItem(at: image, to: world)
        }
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

/// The roots an imaging run copied, by boundary (CR-W13-65): the matrix arms an `observe` rule for each boundary it
/// images (the dry run, the selected boundaries; a successor, the first boundary of each name), and each matching reach
/// images the root on the reaching thread, sharing the last image when nothing was written
/// since, otherwise copying the root into a new numbered folder.
private final class ImageShelf: Sendable {
    /// Where the copies go.
    private let folder: URL
    /// The copies taken so far, in reach order, and the next folder number.
    private let state = Mutex(ImageShelfState())

    /// A shelf putting its copies under `folder`.
    init(folder: URL) {
        self.folder = folder
    }

    /// Arms, in the incarnation of `process`, an `observe` rule per name in `names` that images the root at each reach
    /// `match` selects.
    func arm(_ names: Set<String>, match: CrashScopeMatch, in process: CrashProcess) {
        for name in names.sorted() {
            image(name, match: match, in: process)
        }
    }

    /// Arms, in the incarnation of `process`, an `observe` rule per boundary of `boundaries` that images the root at that
    /// boundary alone: its name at its occurrence.
    func arm(at boundaries: [CrashBoundary], in process: CrashProcess) {
        for boundary in boundaries {
            image(boundary.point.name, match: .occurrence(boundary.occurrence), in: process)
        }
    }

    /// Arms one `observe` rule imaging the root at the reaches of `name` that `match` selects. The rule holds the
    /// incarnation's storage world, not the process, so the scope that holds the rule never holds itself.
    private func image(_ name: String, match: CrashScopeMatch, in process: CrashProcess) {
        let storage = process.storage
        let root = process.incarnation.root
        process.arm(CrashScopeRule(name: name, match: match, action: .observe { [self] boundary in take(boundary, of: storage, root: root) }))
    }

    /// The images taken, in reach order.
    var taken: [ShelvedImage] {
        state.withLock { $0.taken }
    }

    /// The image taken at `boundary`, or why there is none.
    func image(at boundary: CrashBoundary) -> Result<URL, ImageMiss> {
        state.withLock { state in
            state.taken.first { $0.boundary == boundary }?.image ?? .failure(.notTaken)
        }
    }

    /// Images the root of `storage` as a kill at `boundary` would leave it: the last image when nothing was written
    /// since it was taken, otherwise a copy in a new numbered folder.
    private func take(_ boundary: CrashBoundary, of storage: SQLiteTestWorld, root: URL) {
        let previous = state.withLock { $0.taken.last.flatMap { try? $0.image.get() } }
        let number = state.withLock { state in
            state.next += 1
            return state.next
        }
        let destination = folder.appending(path: String(number), directoryHint: .isDirectory)
        let image = Result { () throws(CrashWorldFailure) -> URL in
            try RootImage.take(of: storage, root: root, into: destination, unlessEqualTo: previous)
        }.mapError(ImageMiss.copyFailed)
        state.withLock { $0.taken.append(ShelvedImage(boundary: boundary, image: image)) }
    }
}

/// The mutable part of an image shelf.
private struct ImageShelfState: Sendable {
    /// The images taken, in reach order.
    var taken: [ShelvedImage] = []
    /// The number of the last folder handed out.
    var next = 0
}

/// One image on a shelf.
private struct ShelvedImage: Sendable {
    /// Where it was taken.
    let boundary: CrashBoundary
    /// Its folder, or why the copy failed.
    let image: Result<URL, ImageMiss>
}

/// Why a case has no image to start from.
private enum ImageMiss: Error, Sendable, CustomStringConvertible {
    /// The imaging run never reached the boundary with its rule armed.
    case notTaken
    /// Copying the root failed.
    case copyFailed(CrashWorldFailure)

    /// The reason as a finding names it.
    var description: String {
        switch self {
        case .notTaken: "the run never imaged its boundary"
        case .copyFailed(let failure): "copying the root failed: \(failure)"
        }
    }
}

/// Consecutive boundaries that share one image (nothing was written between them), and that image.
private struct ImageGroup {
    /// The shared image's folder.
    let image: URL
    /// The boundaries, in reach order; never empty.
    let boundaries: [CrashBoundary]
}

/// How the third incarnation after a boundary's second image went, with the boundary that image was taken at.
private struct ThirdIncarnation<Observation: Sendable> {
    /// Where the successor was imaged.
    let boundary: CrashBoundary
    /// What the third incarnation observed, or that it failed.
    let end: RecoveryEnd<Observation>
}
