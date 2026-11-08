import FabricTestScratchTesting
import Foundation
import Testing

/// `scripts/test-report.py --history` (run-17 package E-HISTORY, docs/TESTING.md section 4) on a scratch database:
/// each run's passed and failed outcomes are recorded under the tree hash of the code under test, a test whose history
/// on one tree holds both fails the run as FLAKY with a verdict row attributed to develop or to the branch, and hangs
/// and slow items are kept apart from the outcomes. The streams are the recorded fixtures of `RunnerReportTests`.
@Suite(.scratchDirectory)
struct RunnerHistoryTests {
    /// A pass and then a failure of one test on one tree: the first run passes and reaches no verdict, the second
    /// fails as FLAKY, lists a `flaky` work item and leaves one verdict row naming both outcomes.
    @Test func oppositeOutcomesOnOneTreeGiveAVerdictAndAFailedRun() async throws {
        // Arrange
        let history = try ScratchHistory.make()
        let passing = try EventStream.recorded("recorded-parallel").onlyBundle(of: "RecorderBetaTests")
        let failing = try passing.recordingFailure(of: Self.beta)

        // Act
        let first = try await history.judge([.init(label: "unit", status: 0, stream: passing)], on: .branch)
        let second = try await history.judge([.init(label: "unit", status: 1, stream: failing)], on: .branch)
        let verdicts = try await history.verdicts()

        // Assert
        #expect(first.status == 0, "\(first.failures)")
        #expect(first.flaky.isEmpty)
        #expect(second.status == 1)
        #expect(second.failures.contains {
            $0.hasPrefix("FLAKY \(Self.beta) (unit: passed 1 and failed 1 times) on tree \(CodeUnderTest.branch.tree.prefix(12))")
        })
        #expect(second.workItems.filter { $0.kind == "flaky" }.map(\.testID) == [Self.beta])
        #expect(verdicts.map(\.testID) == [Self.beta])
        #expect(verdicts.first?.tree == CodeUnderTest.branch.tree)
        #expect(verdicts.first?.evidence.map(\.passed) == [1] && verdicts.first?.evidence.map(\.failed) == [1])
    }

    /// A test that recorded a failure and then never ended (its process hung or was killed) beside an earlier pass on
    /// the same tree: the run fails for the hang, but an unfinished outcome is no failure, so there is no verdict; the
    /// hang is a hang item.
    @Test func unfinishedOutcomeBesideAPassGivesNoVerdict() async throws {
        // Arrange
        let history = try ScratchHistory.make()
        let passing = try EventStream.recorded("recorded-parallel").onlyBundle(of: "RecorderBetaTests")
        let hanging = try passing.recordingFailure(of: Self.beta).cutAfter(kind: "issueRecorded", of: Self.beta)

        // Act
        let first = try await history.judge([.init(label: "unit", status: 0, stream: passing)], on: .branch)
        let second = try await history.judge([.init(label: "unit", status: 1, stream: hanging)], on: .branch)
        let hangs = try await history.query("hang", as: HangEntry.self)

        // Assert
        #expect(first.status == 0, "\(first.failures)")
        #expect(second.status == 1)
        #expect(second.failures.contains { $0.hasPrefix("UNFINISHED \(Self.beta) (unit)") })
        #expect(!second.failures.contains { $0.hasPrefix("FLAKY") })
        await #expect(try history.verdicts().isEmpty)
        #expect(hangs.map(\.testID) == [Self.beta] && hangs.first?.times == 1)
    }

    /// The attribution of a flip: `develop` when the tree is a develop commit's or the merge base's tree shows the
    /// same test's flip (the verdict then carries the line the flake intake copies, naming that develop commit);
    /// `branch` when the flip is the branch tree's alone, including when the merge base shows another test's flip.
    /// Every run holds both recorded bundles, so the merge base's history holds the other test too.
    @Test(arguments: Attribution.allCases)
    func flipIsAttributedToDevelopOnlyWhenDevelopShowsIt(attribution: Attribution) async throws {
        // Arrange
        let history = try ScratchHistory.make()
        let both = try EventStream.recorded("recorded-parallel")
        let base = CodeUnderTest.forkPoint
        switch attribution {
        case .branchOnly:
            try await history.judge([.init(label: "unit", status: 1, stream: both)], on: base)
        case .treeOnDevelop:
            break
        case .mergeBaseShowsTheFlip:
            try await history.judge([.init(label: "unit", status: 1, stream: both)], on: base)
            try await history.judge([.init(label: "unit", status: 1, stream: both.recordingFailure(of: Self.beta))], on: base)
        case .mergeBaseShowsAnotherTestsFlip:
            try await history.judge([.init(label: "unit", status: 1, stream: both)], on: base)
            try await history.judge([.init(label: "unit", status: 1, stream: both.recordingFailure(of: Self.alpha))], on: base)
        }
        let code = attribution == .treeOnDevelop ? CodeUnderTest.developTree : CodeUnderTest.branch

        // Act
        try await history.judge([.init(label: "unit", status: 1, stream: both)], on: code)
        let flip = try await history.judge([.init(label: "unit", status: 1, stream: both.recordingFailure(of: Self.beta))], on: code)
        let verdict = try await history.verdicts().first { $0.testID == Self.beta && $0.tree == code.tree }

        // Assert
        #expect(flip.status == 1)
        #expect(flip.flaky.map(\.testID) == [Self.beta])
        #expect(flip.flaky.map(\.attribution) == [attribution.expected])
        #expect(verdict?.attribution == attribution.expected)
        #expect(verdict?.commit == attribution.expectedCommit)
        #expect(verdict?.verdictLine == attribution.expectedLine)
    }

    /// A pass on one tree and a failure on another are two codes' outcomes, never a flip: the failing run fails for
    /// its failure alone.
    @Test func outcomesOfDifferentTreesNeverMakeAFlip() async throws {
        // Arrange
        let history = try ScratchHistory.make()
        let passing = try EventStream.recorded("recorded-parallel").onlyBundle(of: "RecorderBetaTests")

        // Act
        try await history.judge([.init(label: "unit", status: 0, stream: passing)], on: .forkPoint)
        let failed = try await history.judge([.init(label: "unit", status: 1, stream: passing.recordingFailure(of: Self.beta))], on: .branch)

        // Assert
        #expect(failed.status == 1)
        #expect(failed.failures.contains { $0.hasPrefix("FAILED \(Self.beta) (unit)") })
        #expect(failed.flaky.isEmpty)
        await #expect(try history.verdicts().isEmpty)
    }

    /// A parameterized test whose case `2` fails in every run while its other cases pass is deterministic: outcomes
    /// are compared case by case, so two identical runs reach no verdict; the same goes for `fails()`, which fails in
    /// both.
    @Test func caseThatFailsInEveryRunIsNoFlipOfTheCasesThatPass() async throws {
        // Arrange
        let history = try ScratchHistory.make()
        let stream = try EventStream.recorded("recorded-parallel")

        // Act
        try await history.judge([.init(label: "unit", status: 1, stream: stream)], on: .branch)
        let second = try await history.judge([.init(label: "unit", status: 1, stream: stream)], on: .branch)

        // Assert
        #expect(second.status == 1)
        #expect(second.failures.contains { $0.hasPrefix("FAILED RecorderAlphaTests.OutcomeTests/cases(value:) (unit)") })
        #expect(second.flaky.isEmpty)
        await #expect(try history.verdicts().isEmpty)
    }

    /// The case that failed in one run and passed in the next is the flip, and the verdict names that case alone.
    @Test func caseThatFlipsIsAVerdictNamingTheCase() async throws {
        // Arrange
        let history = try ScratchHistory.make()
        let failing = try EventStream.recorded("recorded-parallel")
        let passing = try failing.droppingIssues(of: Self.cases)

        // Act
        try await history.judge([.init(label: "unit", status: 1, stream: failing)], on: .branch)
        let second = try await history.judge([.init(label: "unit", status: 1, stream: passing)], on: .branch)
        let verdict = try await history.verdicts().first { $0.testID == Self.cases }

        // Assert
        #expect(second.flaky.map(\.testID) == [Self.cases])
        #expect(verdict?.evidence.map(\.case) == ["2"])
        #expect(verdict?.evidence.map(\.passed) == [1] && verdict?.evidence.map(\.failed) == [1])
    }

    /// Each locale of the locale suite is its own condition: a test that fails under one locale and passes under
    /// another in the same run is a deterministic locale failure, not a flip.
    @Test func failureUnderOneLocaleOnlyIsNoFlip() async throws {
        // Arrange
        let history = try ScratchHistory.make()
        let passing = try EventStream.recorded("recorded-parallel").onlyBundle(of: "RecorderBetaTests")
        let failing = try passing.recordingFailure(of: Self.beta)

        // Act
        let judged = try await history.judge(
            [.init(label: "locale-tr_TR", status: 1, stream: failing), .init(label: "locale-ar_EG", status: 0, stream: passing)],
            on: .branch)

        // Assert
        #expect(judged.status == 1)
        #expect(judged.failures.contains { $0.hasPrefix("FAILED \(Self.beta) (locale-tr_TR)") })
        #expect(judged.flaky.isEmpty)
    }

    /// A serial `cost` run tests the same suite as the parallel run: a test that passed in one and failed in the
    /// other on one tree depends on scheduling, so it is a flip.
    @Test func flipBetweenAParallelAndACostRunIsAVerdict() async throws {
        // Arrange
        let history = try ScratchHistory.make()
        let passing = try EventStream.recorded("recorded-parallel").onlyBundle(of: "RecorderBetaTests")

        // Act
        try await history.judge([.init(label: "unit", status: 0, stream: passing)], on: .branch)
        let cost = try await history.judge(
            [.init(label: "cost-unit", status: 1, stream: passing.recordingFailure(of: Self.beta))], on: .branch, mode: .cost)

        // Assert
        #expect(cost.status == 1)
        #expect(cost.flaky.map(\.testID) == [Self.beta])
        #expect(cost.flaky.first?.evidence.map(\.variant) == ["unit"])
    }

    /// A unit bundle's call of a per-bundle unit run (`unit-RecorderBetaTests`) runs the unit suite like one `unit`
    /// call: a test that passed there and failed in a serial `cost` run on one tree is a flip of the `unit` variant.
    @Test func flipBetweenAUnitBundleCallAndACostRunIsAVerdictOfTheUnitVariant() async throws {
        // Arrange
        let history = try ScratchHistory.make()
        let passing = try EventStream.recorded("recorded-parallel").onlyBundle(of: "RecorderBetaTests")

        // Act
        try await history.judge([.init(label: "unit-RecorderBetaTests", status: 0, stream: passing)], on: .branch)
        let cost = try await history.judge(
            [.init(label: "cost-unit", status: 1, stream: passing.recordingFailure(of: Self.beta))], on: .branch, mode: .cost)

        // Assert
        #expect(cost.status == 1)
        #expect(cost.flaky.map(\.testID) == [Self.beta])
        #expect(cost.flaky.first?.evidence.map(\.variant) == ["unit"])
    }

    /// A repeated run (`--repeat-until fail`, as a person diagnosing a suspected flake may run one; no gate repeats a
    /// test) whose second iteration of a test failed records each iteration's outcome, so the one run is already a flip.
    @Test func failureInOneIterationOfARepeatedRunIsAVerdict() async throws {
        // Arrange
        let history = try ScratchHistory.make()
        let repeated = try EventStream.recorded("recorded-parallel").onlyBundle(of: "RecorderBetaTests")
            .repeatedOnce(failingTheRepetitionOf: Self.beta)

        // Act
        let judged = try await history.judge([.init(label: "unit", status: 1, stream: repeated)], on: .branch)

        // Assert
        #expect(judged.status == 1)
        #expect(judged.flaky.map(\.testID) == [Self.beta])
        #expect(judged.flaky.first?.evidence.map(\.passed) == [1] && judged.flaky.first?.evidence.map(\.failed) == [1])
    }

    /// A cost run's test over its class target is recorded as a slow item, apart from its passed outcome: the run
    /// passes, and `query slow` names the test, its breach and its own duration.
    @Test func slowTestOfACostRunIsASlowItemAndStaysAPass() async throws {
        // Arrange
        let history = try ScratchHistory.make()
        let slow = try EventStream.recorded("recorded-parallel").onlyBundle(of: "RecorderBetaTests")
            .delayingEnd(of: Self.beta, bySeconds: 4)

        // Act
        let judged = try await history.judge([.init(label: "cost-unit", status: 0, stream: slow)], on: .branch, mode: .cost)
        let entries = try await history.query("slow", as: SlowEntry.self)

        // Assert
        #expect(judged.status == 0, "\(judged.failures)")
        #expect(entries.map(\.testID) == [Self.beta])
        #expect(entries.first?.latestBreach == "target" && entries.first?.times == 1)
        #expect((entries.first?.maxSeconds ?? 0) >= 4)
    }

    /// The queries only read: one against a database that does not exist answers an empty history and creates
    /// nothing, and one against a recorded history leaves its database and its log as they were.
    @Test func queriesNeverWriteTheHistory() async throws {
        // Arrange
        let history = try ScratchHistory.make()
        let missing = try await history.query("flaky", as: VerdictEntry.self)
        let createdByAQuery = FileManager.default.fileExists(atPath: history.database.path(percentEncoded: false))
        let passing = try EventStream.recorded("recorded-parallel").onlyBundle(of: "RecorderBetaTests")
        try await history.judge([.init(label: "unit", status: 0, stream: passing)], on: .branch)
        try await history.judge([.init(label: "unit", status: 1, stream: passing.recordingFailure(of: Self.beta))], on: .branch)
        let before = try history.files()

        // Act
        let flaky = try await history.query("flaky", as: VerdictEntry.self)
        let hangs = try await history.query("hang", as: HangEntry.self)
        let slow = try await history.query("slow", as: SlowEntry.self)

        // Assert
        #expect(missing.isEmpty && !createdByAQuery)
        #expect(flaky.count == 1 && hangs.isEmpty && slow.isEmpty)
        #expect(try history.files() == before)
    }

    /// A history whose last writer left no log files (SQLite removes them when the last connection closes) is still
    /// answered, and the query leaves the database file as it was: the writer checkpointed its run into it.
    @Test func queryOfAHistoryWithoutItsLogFilesAnswersAndWritesNothing() async throws {
        // Arrange
        let history = try ScratchHistory.make()
        let passing = try EventStream.recorded("recorded-parallel").onlyBundle(of: "RecorderBetaTests")
        try await history.judge([.init(label: "unit", status: 0, stream: passing)], on: .branch)
        try await history.judge([.init(label: "unit", status: 1, stream: passing.recordingFailure(of: Self.beta))], on: .branch)
        try history.removeLogFiles()
        let before = try Data(contentsOf: history.database)

        // Act
        let flaky = try await history.query("flaky", as: VerdictEntry.self)

        // Assert
        #expect(flaky.map(\.testID) == [Self.beta])
        #expect(try Data(contentsOf: history.database) == before)
    }

    /// A history the report cannot record the run in makes the run unjudgeable (exit 2, never a pass) with the
    /// reason, writes no report and leaves the database as it was: a run that recorded nothing must not pass, or the
    /// flip it would have shown goes unseen; a database of another layout is refused, never rewritten.
    @Test(arguments: UnwritableHistory.allCases)
    func historyThatCannotBeWrittenFailsTheRun(unwritable: UnwritableHistory) async throws {
        // Arrange
        let passing = try EventStream.recorded("recorded-parallel").onlyBundle(of: "RecorderBetaTests")
        let history = try await unwritable.make(recording: passing)
        let before = try history.files()

        // Act
        let attempt = try await history.attempt([.init(label: "unit", status: 0, stream: passing)], on: .branch)

        // Assert
        #expect(attempt.result.status == 2, "\(attempt.result.standardError)")
        #expect(attempt.result.standardError.hasPrefix("test-report: \(unwritable.refusal(of: history))"),
                "\(attempt.result.standardError)")
        #expect(!FileManager.default.fileExists(atPath: attempt.report.path(percentEncoded: false)))
        #expect(try history.files() == before)
    }

    /// The recorder's test that the Beta streams run.
    static let beta = "RecorderBetaTests.SharedNameTests/same()"
    /// The recorder's Alpha test of the same name.
    static let alpha = "RecorderAlphaTests.SharedNameTests/same()"
    /// The recorder's parameterized test, whose case `2` fails.
    static let cases = "RecorderAlphaTests.OutcomeTests/cases(value:)"
}

/// `scripts/test.sh` names the code under test by its tree hash and records the run's outcomes in the shared history,
/// without touching a tracked file (the stand-in repository is a git repository of its own).
@Suite(.scratchDirectory)
struct RunnerHistoryRecordingTests {
    /// A clean work tree is named by HEAD's tree. A dirty one by the tree of its content, tracked and untracked: equal
    /// in two worktrees of one repository with the same changes, and never HEAD's.
    @Test func equalContentInTwoWorktreesHashesEqual() async throws {
        // Arrange
        let repository = try await RunnerStandIns.make()
        defer { try? FileManager.default.removeItem(at: repository.scratch) }
        let other = repository.scratch.appending(path: "other", directoryHint: .isDirectory)
        try await repository.git(["worktree", "add", "-q", "-b", "feature", other.path(percentEncoded: false)])
        let head = try await repository.git(["rev-parse", "HEAD^{tree}"]).standardOutput
        let clean = try await Tooling.run(repository.runner, arguments: ["tree"], environment: repository.environment)
        for root in [repository.repositoryRoot, other] {
            let classes = root.appending(path: "scripts/test-classes.txt")
            try (String(contentsOf: classes, encoding: .utf8) + "RecorderBetaTests unit\n").write(to: classes, atomically: true, encoding: .utf8)
            try "an untracked file\n".write(to: root.appending(path: "notes.txt"), atomically: true, encoding: .utf8)
        }

        // Act
        let here = try await Tooling.run(repository.runner, arguments: ["tree"], environment: repository.environment)
        let there = try await Tooling.run(other.appending(path: "scripts/test.sh"), arguments: ["tree"], environment: repository.environment)

        // Assert
        #expect(clean.status == 0 && here.status == 0 && there.status == 0, "\(here.standardError)\(there.standardError)")
        #expect(clean.standardOutput == head)
        #expect(here.standardOutput == there.standardOutput)
        #expect(here.standardOutput != head && here.standardOutput.count == head.count)
    }

    /// A dirty work tree's hash covers every untracked, unignored file: an untracked file alone makes it differ from
    /// HEAD's, a change to that file's content alone makes it differ again (so a run before a new file and one after
    /// it never share a history), and a file in an ignored folder changes nothing.
    @Test func untrackedContentChangesTheTreeAndIgnoredContentDoesNot() async throws {
        // Arrange
        let repository = try await RunnerStandIns.make()
        defer { try? FileManager.default.removeItem(at: repository.scratch) }
        let notes = repository.repositoryRoot.appending(path: "notes.txt")
        let ignored = repository.repositoryRoot.appending(path: "build", directoryHint: .isDirectory)
        let tree = { () async throws -> ProcessResult in
            try await Tooling.run(repository.runner, arguments: ["tree"], environment: repository.environment)
        }
        let clean = try await tree()

        // Act
        try "first\n".write(to: notes, atomically: true, encoding: .utf8)
        let first = try await tree()
        try "second\n".write(to: notes, atomically: true, encoding: .utf8)
        let second = try await tree()
        try FileManager.default.createDirectory(at: ignored, withIntermediateDirectories: true)
        try "ignored\n".write(to: ignored.appending(path: "notes.txt"), atomically: true, encoding: .utf8)
        let withIgnored = try await tree()

        // Assert
        #expect([clean, first, second, withIgnored].allSatisfy { $0.status == 0 },
                "\([clean, first, second, withIgnored].map(\.standardError))")
        #expect(first.standardOutput != clean.standardOutput)
        #expect(second.standardOutput != first.standardOutput && second.standardOutput != clean.standardOutput)
        #expect(withIgnored.standardOutput == second.standardOutput)
    }

    /// A same-size rewrite in the second the index was refreshed after a restore (one mutation run right after the
    /// last one's restore) is hashed: git trusts a file's stat data, in whole seconds, only for an entry older than
    /// the index file, so the tree is the rewritten content's, never HEAD's. The repository ignores change times
    /// because a test cannot set them; the race needs them equal too.
    @Test func sameSizeRewriteInTheSecondOfARefreshGetsATreeOfItsOwn() async throws {
        // Arrange
        let repository = try await RunnerStandIns.make()
        defer { try? FileManager.default.removeItem(at: repository.scratch) }
        let value = repository.repositoryRoot.appending(path: "value.txt")
        try "value = 60\n".write(to: value, atomically: true, encoding: .utf8)
        try await repository.git(["add", "value.txt"])
        try await repository.git(["commit", "-q", "-m", "Add the value"])
        try await repository.git(["config", "core.trustctime", "false"])
        let head = try await repository.git(["rev-parse", "HEAD^{tree}"]).standardOutput
        let second = [FileAttributeKey.modificationDate: Date(timeIntervalSince1970: 1_000_000_000)]
        try "value = 60\n".write(to: value, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes(second, ofItemAtPath: value.path(percentEncoded: false))
        try await repository.git(["update-index", "-q", "--refresh"])
        try FileManager.default.setAttributes(
            second, ofItemAtPath: repository.repositoryRoot.appending(path: ".git/index").path(percentEncoded: false))
        let handle = try FileHandle(forWritingTo: value)
        try handle.write(contentsOf: Data("value = 30\n".utf8))
        try handle.close()
        try FileManager.default.setAttributes(second, ofItemAtPath: value.path(percentEncoded: false))

        // Act
        let tree = try await Tooling.run(repository.runner, arguments: ["tree"], environment: repository.environment)

        // Assert
        let status = try await repository.git(["--no-optional-locks", "status", "--porcelain"]).standardOutput
        let blob = try await repository.git(["hash-object", "value.txt"]).standardOutput
        let recorded = try await repository.git(["rev-parse", "\(tree.standardOutput.trimmingCharacters(in: .newlines)):value.txt"])
        #expect(status == " M value.txt\n")
        #expect(tree.status == 0, "\(tree.standardError)")
        #expect(tree.standardOutput != head)
        #expect(recorded.standardOutput == blob)
    }

    /// A git status that fails is no clean work tree: `tree` fails, saying so, and prints no tree.
    @Test func failingGitStatusIsAnError() async throws {
        // Arrange
        let repository = try await RunnerStandIns.make()
        defer { try? FileManager.default.removeItem(at: repository.scratch) }
        try "not an index\n".write(
            to: repository.repositoryRoot.appending(path: ".git/index"), atomically: true, encoding: .utf8)

        // Act
        let tree = try await Tooling.run(repository.runner, arguments: ["tree"], environment: repository.environment)

        // Assert
        #expect(tree.status == 1)
        #expect(tree.standardOutput.isEmpty)
        #expect(tree.standardError.contains("test.sh: git status failed in "), "\(tree.standardError)")
        #expect(tree.standardError.contains("test.sh: cannot name the code under test by its tree hash"))
    }

    /// A history the runner cannot record in fails the run although every test passed, naming the history.
    @Test func runWhoseHistoryCannotBeWrittenFails() async throws {
        // Arrange
        let repository = try await RunnerStandIns.make()
        defer { try? FileManager.default.removeItem(at: repository.scratch) }
        try repository.classify("RecorderBetaTests", as: "unit")
        let streams = try RunnerStreams(in: repository)
        try FileManager.default.createDirectory(
            at: repository.history.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "not a database\n".write(to: repository.history, atomically: true, encoding: .utf8)

        // Act
        let run = try await Tooling.run(repository.runner, arguments: ["unit"], environment: streams.passing)

        // Assert
        #expect(run.status == 1)
        #expect(run.standardError.contains(
            "test-report: cannot open the history \(repository.history.path(percentEncoded: false)): file is not a database"),
            "\(run.standardError)")
    }

    /// Two runs of a dirty work tree with opposite outcomes: the second fails as FLAKY, attributed to the branch, and
    /// neither run changes a tracked file, the index, HEAD or the verdict file; the outcomes are in the repository's
    /// history.
    @Test func runNeverModifiesATrackedFile() async throws {
        // Arrange
        let repository = try await RunnerStandIns.make()
        defer { try? FileManager.default.removeItem(at: repository.scratch) }
        try repository.classify("RecorderBetaTests", as: "unit")
        try "an untracked file\n".write(to: repository.repositoryRoot.appending(path: "notes.txt"), atomically: true, encoding: .utf8)
        let streams = try RunnerStreams(in: repository)
        let before = try await TrackedState(of: repository)

        // Act
        let first = try await Tooling.run(repository.runner, arguments: ["unit"], environment: streams.passing)
        let second = try await Tooling.run(repository.runner, arguments: ["unit"], environment: streams.failing)
        let after = try await TrackedState(of: repository)
        let verdicts = try await Tooling.run(repository.runner, arguments: ["report", "flaky", "--json"], environment: repository.environment)
        let entries = try JSONDecoder().decode([VerdictEntry].self, from: Data(verdicts.standardOutput.utf8))

        // Assert
        #expect(first.status == 0, "\(first.standardError)")
        #expect(second.status == 1)
        #expect(second.standardError.contains("test-report: FLAKY \(RunnerHistoryTests.beta) (unit: passed 1 and failed 1 times)"))
        #expect(after == before)
        #expect(entries.map(\.attribution) == ["branch"])
    }

    /// The runner tells develop's trees from a branch's: a flip on a clean develop commit, or on a branch commit
    /// whose tree a develop commit also has (its merge base shows nothing), is attributed to develop and its verdict
    /// line names that develop commit; a flip on a branch commit of its own is attributed to the branch.
    @Test(arguments: RunnerCommit.allCases)
    func runnerAttributesAFlipByWhereItsTreeLies(commit: RunnerCommit) async throws {
        // Arrange
        let repository = try await RunnerStandIns.make()
        defer { try? FileManager.default.removeItem(at: repository.scratch) }
        let streams = try RunnerStreams(in: repository)
        if commit == .branch {
            try await repository.git(["checkout", "-q", "-b", "feature"])
        }
        try repository.classify("RecorderBetaTests", as: "unit")
        try await repository.git(["commit", "-q", "-a", "-m", "Classify the recorder"])
        let developCommit = try await repository.git(["rev-parse", "develop"]).standardOutput.trimmingCharacters(in: .newlines)
        if commit == .branchWithADevelopTree {
            try await repository.git(["checkout", "-q", "-b", "feature", "HEAD~1"])
            try repository.classify("RecorderBetaTests", as: "unit")
            try await repository.git(["commit", "-q", "-a", "-m", "Classify the recorder on the branch"])
        }
        let head = try await repository.git(["rev-parse", "HEAD"]).standardOutput.trimmingCharacters(in: .newlines)
        let named = commit == .branch ? head : developCommit

        // Act
        let first = try await Tooling.run(repository.runner, arguments: ["unit"], environment: streams.passing)
        let second = try await Tooling.run(repository.runner, arguments: ["unit"], environment: streams.failing)
        let verdicts = try await Tooling.run(repository.runner, arguments: ["report", "flaky", "--json"], environment: repository.environment)
        let entries = try JSONDecoder().decode([VerdictEntry].self, from: Data(verdicts.standardOutput.utf8))

        // Assert
        #expect(first.status == 0, "\(first.standardError)")
        #expect(second.status == 1)
        #expect(entries.map(\.attribution) == [commit.attribution])
        #expect(entries.first?.commit == named)
        #expect(entries.first?.verdictLine == (commit == .branch
            ? nil : "RecorderBetaTests.SharedNameTests/same | flaky | \(named.prefix(8)) | pending flake-intake"))
    }

    /// `report` with flaky, slow or hang reads the history and nothing else: it builds nothing. Any other word after
    /// `report` is refused as an argument of the release report's run, before anything is built.
    @Test func reportReadsTheHistoryWithoutBuilding() async throws {
        // Arrange
        let repository = try await RunnerStandIns.make()
        defer { try? FileManager.default.removeItem(at: repository.scratch) }

        // Act
        let hang = try await Tooling.run(repository.runner, arguments: ["report", "hang"], environment: repository.environment)
        let unknown = try await Tooling.run(repository.runner, arguments: ["report", "budget"], environment: repository.environment)

        // Assert
        #expect(hang.status == 0, "\(hang.standardError)")
        #expect(hang.standardOutput.hasPrefix("no hang entries in "))
        #expect(unknown.status == 1)
        #expect(unknown.standardError.contains("test.sh: unknown argument budget"))
        #expect(try repository.lines(of: repository.swiftLog).isEmpty)
        #expect(!FileManager.default.fileExists(atPath: repository.history.path(percentEncoded: false)))
    }
}

/// Where a flip's tree lies, and the attribution, develop commit and verdict line it must get.
enum Attribution: String, CaseIterable, Sendable, CustomTestStringConvertible {
    /// A branch tree whose merge base passed the test.
    case branchOnly
    /// A branch tree that is also the tree of a first-parent develop commit.
    case treeOnDevelop
    /// A branch tree whose merge base's tree already shows the same flip.
    case mergeBaseShowsTheFlip
    /// A branch tree whose merge base's tree shows a flip of another test only.
    case mergeBaseShowsAnotherTestsFlip

    /// The case's name.
    var testDescription: String { rawValue }

    /// The attribution the verdict must carry.
    var expected: String {
        switch self {
        case .treeOnDevelop, .mergeBaseShowsTheFlip: "develop"
        case .branchOnly, .mergeBaseShowsAnotherTestsFlip: "branch"
        }
    }

    /// The commit the verdict names: the develop commit the flip was seen on (the merge base when only its history
    /// shows it), otherwise the branch's.
    var expectedCommit: String {
        switch self {
        case .treeOnDevelop: CodeUnderTest.developTree.developCommit ?? ""
        case .mergeBaseShowsTheFlip: CodeUnderTest.forkPoint.head
        case .branchOnly, .mergeBaseShowsAnotherTestsFlip: CodeUnderTest.branch.head
        }
    }

    /// The line the flake intake copies into scripts/test-verdicts.txt: a develop verdict's only.
    var expectedLine: String? {
        expected == "develop"
            ? "RecorderBetaTests.SharedNameTests/same | flaky | \(expectedCommit.prefix(8)) | pending flake-intake" : nil
    }
}

/// A history the report cannot record a run in.
enum UnwritableHistory: String, CaseIterable, Sendable, CustomTestStringConvertible {
    /// A database a script of another layout made (`user_version` 7).
    case foreignLayout
    /// A recorded history whose database file is read-only.
    case readOnlyDatabase
    /// A file that is not a SQLite database.
    case notADatabase
    /// A history whose folder is a regular file, so the folder cannot be made.
    case folderIsAFile

    /// The case's name.
    var testDescription: String { rawValue }

    /// The history in its unwritable state; `passing` is the stream a recorded history holds.
    func make(recording passing: EventStream) async throws -> ScratchHistory {
        switch self {
        case .foreignLayout:
            let history = try ScratchHistory.make()
            try await history.execute("CREATE TABLE runs (run INTEGER PRIMARY KEY); PRAGMA user_version = 7;")
            return history
        case .readOnlyDatabase:
            let history = try ScratchHistory.make()
            try await history.judge([.init(label: "unit", status: 0, stream: passing)], on: .branch)
            try FileManager.default.setAttributes(
                [.posixPermissions: 0o444], ofItemAtPath: history.database.path(percentEncoded: false))
            return history
        case .notADatabase:
            let history = try ScratchHistory.make()
            try "not a database\n".write(to: history.database, atomically: true, encoding: .utf8)
            return history
        case .folderIsAFile:
            let history = try ScratchHistory.makeInSubfolder()
            try "a file\n".write(to: history.database.deletingLastPathComponent(), atomically: true, encoding: .utf8)
            return history
        }
    }

    /// The start of the report's refusal, after `test-report: `.
    func refusal(of history: ScratchHistory) -> String {
        let path = history.database.path(percentEncoded: false)
        return switch self {
        case .foreignLayout: "the history \(path) has layout 7, this script knows 1"
        case .readOnlyDatabase: "cannot record the history in \(path): attempt to write a readonly database"
        case .notADatabase: "cannot open the history \(path): file is not a database"
        case .folderIsAFile: "cannot open the history \(path): "
        }
    }
}

/// The commit a runner test's flip happens on.
enum RunnerCommit: String, CaseIterable, Sendable, CustomTestStringConvertible {
    /// A commit of develop itself.
    case develop
    /// A commit of a branch forked from develop.
    case branch
    /// A commit of a branch forked before a develop commit that made the same change, so both have one tree.
    case branchWithADevelopTree

    /// The case's name.
    var testDescription: String { rawValue }

    /// The attribution a flip on the commit must get.
    var attribution: String {
        self == .branch ? "branch" : "develop"
    }
}

/// The code a judged run claims to have tested, as scripts/test.sh passes it to the report.
struct CodeUnderTest {
    /// Its tree hash.
    let tree: String
    /// The commit checked out.
    let head: String
    /// The merge base with develop, if any.
    let base: CodeUnderTest.Base?
    /// The first-parent develop commit whose tree is `tree`, if any.
    let developCommit: String?

    /// A merge base: its commit and its tree.
    struct Base {
        /// The commit.
        let commit: String
        /// Its tree.
        let tree: String
    }

    /// The develop commit the branch forked from, as a code of its own (a develop tree, its own merge base).
    static let forkPoint = CodeUnderTest(
        tree: String(repeating: "b", count: 40), head: String(repeating: "1", count: 40),
        base: Base(commit: String(repeating: "1", count: 40), tree: String(repeating: "b", count: 40)),
        developCommit: String(repeating: "1", count: 40))
    /// A branch commit whose merge base is `forkPoint`.
    static let branch = CodeUnderTest(
        tree: String(repeating: "c", count: 40), head: String(repeating: "2", count: 40),
        base: Base(commit: forkPoint.head, tree: forkPoint.tree), developCommit: nil)
    /// A branch commit forked from `forkPoint` whose tree is also a later develop commit's (it holds the same
    /// changes): its merge base shows nothing, the tree alone makes a flip develop's.
    static let developTree = CodeUnderTest(
        tree: String(repeating: "d", count: 40), head: String(repeating: "3", count: 40),
        base: Base(commit: forkPoint.head, tree: forkPoint.tree), developCommit: String(repeating: "4", count: 40))
}

/// A history database in a scratch folder, and runs of scripts/test-report.py that record into it.
struct ScratchHistory {
    /// The scratch folder.
    let folder: URL
    /// The history database: `history.sqlite` in `folder`, or deeper when a test needs its folder to be something else.
    let database: URL

    /// A new, empty scratch folder (the database does not exist yet).
    static func make() throws -> ScratchHistory {
        let folder = try Tooling.makeScratchDirectory()
        return ScratchHistory(folder: folder, database: folder.appending(path: "history.sqlite"))
    }

    /// A new scratch folder whose database lies in `history/`, which does not exist yet.
    static func makeInSubfolder() throws -> ScratchHistory {
        let folder = try Tooling.makeScratchDirectory()
        return ScratchHistory(folder: folder, database: folder.appending(path: "history/history.sqlite"))
    }

    /// Writes the streams of one run and its manifest into a fresh subfolder and judges them with the history of
    /// `code`; a report that refused its inputs throws.
    @discardableResult
    func judge(_ calls: [ReportRun.Call], on code: CodeUnderTest, mode: ReportRun.Mode = .run) async throws -> HistoryJudgement {
        let attempt = try await self.attempt(calls, on: code, mode: mode)
        guard attempt.result.status != 2 else {
            throw ToolingError.runnerCallsUnexpected("the report refused its inputs: \(attempt.result.standardError)")
        }
        let report = try JSONDecoder().decode(HistoryReport.self, from: Data(contentsOf: attempt.report))
        return HistoryJudgement(
            status: attempt.result.status, failures: report.failures, flaky: report.flaky,
            workItems: try JSONDecoder().decode([WorkItem].self, from: Data(contentsOf: attempt.workItems)))
    }

    /// Writes the streams of one run and its manifest into a fresh subfolder and runs the report on them with the
    /// history of `code`, whatever it answers: its exit status and output, and where its reports would be.
    func attempt(_ calls: [ReportRun.Call], on code: CodeUnderTest, mode: ReportRun.Mode = .run) async throws -> HistoryAttempt {
        let run = try Tooling.makeScratchDirectory()
        var manifest = ""
        for (index, call) in calls.enumerated() {
            let file = run.appending(path: "events-\(index).jsonl")
            try call.stream?.write(to: file)
            manifest += "\(call.label)\t\(call.status)\t\(file.path(percentEncoded: false))\t1\t"
                + "\(run.appending(path: "xunit-\(index).xml").path(percentEncoded: false))\n"
        }
        let files = [
            "manifest.tsv": manifest, "verdicts.txt": "# no deleted tests\n", "classes.txt": ReportRun.recorderClasses,
            "budgets.txt": "unit 180\n",
        ]
        for (name, text) in files {
            try text.write(to: run.appending(path: name), atomically: true, encoding: .utf8)
        }
        let path = { (name: String) in run.appending(path: name).path(percentEncoded: false) }
        var arguments = [
            "-I", Tooling.script("test-report.py").path(percentEncoded: false), "--mode", mode.rawValue,
            "--manifest", path("manifest.tsv"), "--verdicts", path("verdicts.txt"), "--classes", path("classes.txt"),
            "--budgets", path("budgets.txt"), "--json", path("report.json"), "--markdown", path("report.md"),
            "--work-items", path("work-items.json"), "--history", database.path(percentEncoded: false),
            "--tree", code.tree, "--head", code.head, "--dirty", "no", "--worktree", "/worktree",
            "--run-label", run.lastPathComponent,
        ]
        if let developCommit = code.developCommit {
            arguments += ["--develop-commit", developCommit]
        }
        if let base = code.base {
            arguments += ["--base-commit", base.commit, "--base-tree", base.tree]
        }
        return HistoryAttempt(
            result: try await Tooling.run(URL(filePath: "/usr/bin/python3"), arguments: arguments),
            report: run.appending(path: "report.json"), workItems: run.appending(path: "work-items.json"))
    }

    /// Runs `sql` on the database with Python's sqlite3, as another writer would; a failure throws.
    func execute(_ sql: String) async throws {
        let result = try await Tooling.run(
            URL(filePath: "/usr/bin/python3"),
            arguments: [
                "-I", "-c", "import sqlite3, sys; c = sqlite3.connect(sys.argv[1]); c.executescript(sys.argv[2]); c.close()",
                database.path(percentEncoded: false), sql,
            ])
        guard result.status == 0 else {
            throw ToolingError.scratchSetupFailed("sqlite3 \(sql): \(result.standardError)")
        }
    }

    /// The JSON answer of `query kind` over the database.
    func query<Entry: Decodable>(_ kind: String, as type: Entry.Type) async throws -> [Entry] {
        let result = try await Tooling.run(
            URL(filePath: "/usr/bin/python3"),
            arguments: [
                "-I", Tooling.script("test-report.py").path(percentEncoded: false), "query", kind,
                "--history", database.path(percentEncoded: false), "--json",
            ])
        guard result.status == 0 else {
            throw ToolingError.runnerCallsUnexpected("query \(kind) failed: \(result.standardError)")
        }
        return try JSONDecoder().decode([Entry].self, from: Data(result.standardOutput.utf8))
    }

    /// Every verdict the database holds.
    func verdicts() async throws -> [VerdictEntry] {
        try await query("flaky", as: VerdictEntry.self)
    }

    /// Removes the write-ahead log and the shared-memory index, as SQLite does when the last connection closes.
    func removeLogFiles() throws {
        for suffix in ["-wal", "-shm"] {
            let url = URL(filePath: database.path(percentEncoded: false) + suffix)
            if FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) {
                try FileManager.default.removeItem(at: url)
            }
        }
    }

    /// The bytes of the database and of its write-ahead log (empty when absent); SQLite's shared-memory index is
    /// left out, since every reader maps it.
    func files() throws -> [Data] {
        try ["", "-wal"].map { suffix in
            let url = URL(filePath: database.path(percentEncoded: false) + suffix)
            return FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) ? try Data(contentsOf: url) : Data()
        }
    }
}

/// One run of the report with a history, judged or refused.
struct HistoryAttempt {
    /// The report's exit status and output.
    let result: ProcessResult
    /// Where the JSON report is written when the run is judged.
    let report: URL
    /// Where build/test-work-items.json is written when the run is judged.
    let workItems: URL
}

/// What one judged run produced.
struct HistoryJudgement {
    /// The report's exit status.
    let status: Int32
    /// Every reason the run failed.
    let failures: [String]
    /// The verdicts this run reached.
    let flaky: [FlakyVerdict]
    /// build/test-work-items.json.
    let workItems: [WorkItem]
}

/// The part of the JSON report the history tests read.
struct HistoryReport: Decodable {
    /// Every reason the run failed.
    let failures: [String]
    /// The verdicts this run reached.
    let flaky: [FlakyVerdict]
}

/// One flipping case of a verdict.
struct Flip: Decodable, Equatable {
    /// The suite variant (the call's label without `cost-`).
    let variant: String
    /// The case's display name, empty for a test without cases.
    let `case`: String
    /// How many passed outcomes the tree holds.
    let passed: Int
    /// How many failed outcomes the tree holds.
    let failed: Int
}

/// A verdict as the run's report lists it.
struct FlakyVerdict: Decodable {
    /// The test.
    let testID: String
    /// develop or branch.
    let attribution: String
    /// Its flipping cases.
    let evidence: [Flip]
}

/// A verdict as `query flaky` lists it.
struct VerdictEntry: Decodable {
    /// The test.
    let testID: String
    /// The tree it flipped on.
    let tree: String
    /// develop or branch.
    let attribution: String
    /// The develop commit the verdict was reached on, or the branch's commit.
    let commit: String
    /// Its flipping cases.
    let evidence: [Flip]
    /// The line the flake intake copies, for a develop verdict.
    let verdictLine: String?
}

/// A hanging test as `query hang` lists it.
struct HangEntry: Decodable {
    /// The test.
    let testID: String
    /// How many runs it was unfinished in.
    let times: Int
}

/// A slow test as `query slow` lists it.
struct SlowEntry: Decodable {
    /// The test.
    let testID: String
    /// How many cost runs found it over its target.
    let times: Int
    /// Its largest own duration.
    let maxSeconds: Double
    /// target or ceiling.
    let latestBreach: String
}

/// The stand-in environments of runner tests whose `swift test` writes the recorded Beta bundle passing or failing.
struct RunnerStreams {
    /// The environment whose stream passes the Beta test.
    let passing: [String: String]
    /// The environment whose stream fails it.
    let failing: [String: String]

    /// Writes both streams into the repository's scratch folder.
    init(in repository: RunnerStandIns) throws {
        let beta = try EventStream.recorded("recorded-parallel").onlyBundle(of: "RecorderBetaTests")
        let pass = repository.scratch.appending(path: "pass.jsonl")
        let fail = repository.scratch.appending(path: "fail.jsonl")
        try beta.write(to: pass)
        try beta.recordingFailure(of: RunnerHistoryTests.beta).write(to: fail)
        passing = repository.environment.merging(["FAKE_SWIFT_EVENTS": pass.path(percentEncoded: false)]) { _, new in new }
        failing = repository.environment.merging(["FAKE_SWIFT_EVENTS": fail.path(percentEncoded: false)]) { _, new in new }
    }
}

/// Everything a run must leave as it was: the work tree's status, the index, HEAD and the verdict file.
struct TrackedState: Equatable {
    /// `git status --porcelain` with every untracked file.
    let status: String
    /// The index file's bytes.
    let index: Data
    /// The commit checked out.
    let head: String
    /// scripts/test-verdicts.txt.
    let verdicts: String

    /// The repository's state now.
    init(of repository: RunnerStandIns) async throws {
        status = try await repository.git(["--no-optional-locks", "status", "--porcelain=v1", "--untracked-files=all"]).standardOutput
        index = try Data(contentsOf: repository.repositoryRoot.appending(path: ".git/index"))
        head = try await repository.git(["rev-parse", "HEAD"]).standardOutput
        verdicts = try String(contentsOf: repository.verdicts, encoding: .utf8)
    }
}

extension EventStream {
    /// The stream without any issue recorded for the function `identity`, as if every case of it had passed.
    func droppingIssues(of identity: String) throws -> EventStream {
        EventStream(lines: try lines.filter { line in
            let record = try Self.parse(line)
            return !(record.payloadKind == "issueRecorded" && record.testID?.hasPrefix(identity + "/") == true)
        })
    }

    /// The stream of a run repeated once (`--repeat-until fail --maximum-repetitions 2`): every event of the bundle's
    /// run follows again before `runEnded`, 10 seconds later and with iteration 2, and the function `identity`
    /// records an expectation failure in that second iteration only.
    func repeatedOnce(failingTheRepetitionOf identity: String) throws -> EventStream {
        guard let started = try lines.firstIndex(where: { try Self.parse($0).payloadKind == "runStarted" }),
            let ended = try lines.lastIndex(where: { try Self.parse($0).payloadKind == "runEnded" }), started < ended
        else {
            throw ToolingError.scratchSetupFailed("the stream holds no run to repeat")
        }
        var repetition: [String] = []
        for line in lines[(started + 1)..<ended] {
            var record = try Self.parse(line)
            guard var payload = record.json["payload"] as? [String: Any] else {
                continue
            }
            if payload["iteration"] != nil {
                payload["iteration"] = 2
            }
            if var instant = payload["instant"] as? [String: Any], let absolute = instant["absolute"] as? Double {
                instant["absolute"] = absolute + 10
                payload["instant"] = instant
            }
            record.json["payload"] = payload
            repetition.append(try record.serialized())
        }
        let failing = try EventStream(lines: repetition).recordingFailure(of: identity)
        return EventStream(lines: Array(lines[...started]) + Array(lines[(started + 1)..<ended]) + failing.lines + Array(lines[ended...]))
    }

    /// One line parsed.
    private static func parse(_ line: String) throws -> EventRecord {
        guard let json = try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any] else {
            throw ToolingError.scratchSetupFailed("a fixture line is not a JSON object: \(line)")
        }
        return EventRecord(json: json)
    }
}
