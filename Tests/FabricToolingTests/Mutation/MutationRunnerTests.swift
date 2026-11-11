import FabricTestScratchTesting
import Foundation
import Testing

/// A scratch repository for `scripts/mutate.sh`: a `Sources/` tree the runner mutates, with build and test commands
/// that are shell lines over the fixture, so no case compiles Swift.
struct MutationRoot {
    /// The repository root.
    let url: URL

    /// A root holding `files`, repository-relative paths to their text.
    static func make(_ files: [String: String]) throws -> MutationRoot {
        let url = try Tooling.makeScratchDirectory().appending(path: "repository", directoryHint: .isDirectory)
        let root = MutationRoot(url: url)
        for (path, text) in files {
            try root.write(path, text)
        }
        return root
    }

    /// Writes `text` to the root-relative `path`, creating its folders.
    func write(_ path: String, _ text: String) throws {
        let file = url.appending(path: path)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: file)
    }

    /// The bytes of the root-relative `path`.
    func bytes(_ path: String) throws -> Data {
        try Data(contentsOf: url.appending(path: path))
    }

    /// Whether the root-relative `path` exists.
    func exists(_ path: String) -> Bool {
        FileManager.default.fileExists(atPath: url.appending(path: path).path(percentEncoded: false))
    }

    /// The resolved path of the root, as the runner names it.
    var path: String {
        var path = url.resolvingSymlinksInPath().path(percentEncoded: false)
        if path.hasSuffix("/") { path.removeLast() }
        return path
    }

    /// Runs `scripts/mutate.sh --root <root>` with `arguments`.
    func mutate(_ arguments: [String]) async throws -> ProcessResult {
        try await Tooling.run(Tooling.script("mutate.sh"), arguments: ["--root", path] + arguments)
    }
}

/// The fixture files of the runner's cases.
enum MutationFixture {
    /// One function with one comparison, the subject of the survivor and restore cases.
    static let calc = """
        /// Whether a person of this age is an adult.
        func isAdult(_ age: Int) -> Bool {
            return age >= 18
        }

        """

    /// A second file with one comparison, so a run changes two files.
    static let rate = """
        /// Whether a rate is over its limit.
        func isOver(_ rate: Int, limit: Int) -> Bool {
            return rate > limit
        }

        """

    /// A protocol requirement, a multi-line signature returning an optional and comparisons in `where` clauses.
    static let scopes = """
        /// A source of values.
        protocol Source {
            /// The next value.
            func next() -> Int
        }

        /// Finds values.
        struct Finder<Value> where Value: Equatable {
            /// The first match, or nil.
            func first(
                of value: Value,
                in values: [Value]
            ) -> Value? {
                return values.first { $0 == value }
            }
        }

        extension Finder where Value == Int {
            /// Resets nothing.
            func reset() {
                log()
            }
        }

        """

    /// A cancellation guard with its else block and a cancellation read in an `if`.
    static let cancel = """
        /// Runs until cancelled.
        struct Loop {
            /// One pass.
            func run() async {
                guard !Task.isCancelled else {
                    return
                }
                if Task.isCancelled || stopped {
                    stop()
                }
            }
        }

        """

    /// A switch whose arms are one call each, as the dispatch template of `Sources/Fabric/main.swift` is.
    static let dispatch = """
        /// Runs the role the arguments select.
        switch LaunchRole.select(CommandLine.arguments) {
        case .agent: AgentRole.run()
        case .app: AppRole.run()
        }

        """

    /// A file with one site of each of the seven operators.
    static let ledger = """
        /// One site of each operator.
        struct Ledger {
            /// The rows written.
            var rows: [Int] = []

            /// Records a row and reports whether the ledger grew.
            mutating func record(_ value: Int, in txn: inout Transaction) async throws -> Bool {
                try Task.checkCancellation()
                if value > 0 {
                    try txn.execute(value)
                }
                rows.append(value)
                await first()
                await second()
                return rows.count >= 1
            }

            /// Clears the ledger.
            mutating func clear() {
                rows = []
            }
        }

        """
}

/// `scripts/mutate.sh` (PLAN W15.1): every operator makes its mutant, sampling repeats for a seed, a fixture whose tests
/// assert nothing leaves its mutant alive while an asserting one kills it, every changed file is restored byte for byte
/// (after a normal run, a signal and a SIGKILL), and the runner touches nothing outside its repository's `Sources/`.
@Suite(.scratchDirectory)
struct MutationRunnerTests {
    /// A test command that never fails lets the comparison's mutant survive and names it; one that checks the
    /// comparison kills the same mutant, so the survivor is the missing assertion's.
    @Test func mutationRunnerFindsASurvivorInAFixtureWithoutAssertions() async throws {
        // Arrange
        let blind = try MutationRoot.make(["Sources/Calc/Calc.swift": MutationFixture.calc])
        let asserting = try MutationRoot.make(["Sources/Calc/Calc.swift": MutationFixture.calc])
        let options = ["--operators", "swap-comparison", "--build-command", "true", "Sources/Calc/Calc.swift"]

        // Act
        let unasserted = try await blind.mutate(options + ["--test-command", "true"])
        let checked = try await asserting.mutate(options + ["--test-command", "grep -qF 'age >= 18' \"$MUTATE_FILE\""])

        // Assert
        #expect(
            unasserted.standardOutput == """
                survivors:
                Sources/Calc/Calc.swift:3: swap-comparison: `return age >= 18` -> `return age > 18`
                summary:
                | Target | Mutants | Killed | Survived | Not viable | Hangs | Not run |
                |--------|---------|--------|----------|------------|-------|---------|
                | Calc | 1 | 0 | 1 | 0 | 0 | 0 |

                """)
        #expect(unasserted.status == 1)
        #expect(
            checked.standardOutput == """
                survivors:
                summary:
                | Target | Mutants | Killed | Survived | Not viable | Hangs | Not run |
                |--------|---------|--------|----------|------------|-------|---------|
                | Calc | 1 | 1 | 0 | 0 | 0 | 0 |

                """)
        #expect(checked.status == 0)
    }

    /// A mutant whose build fails is not viable: it counts apart and never as killed or alive.
    @Test func mutantThatDoesNotBuildIsNotViable() async throws {
        // Arrange
        let root = try MutationRoot.make(["Sources/Calc/Calc.swift": MutationFixture.calc])

        // Act
        let result = try await root.mutate([
            "--operators", "swap-comparison", "--build-command", "grep -qF 'age >= 18' \"$MUTATE_FILE\"",
            "--test-command", "true", "Sources/Calc/Calc.swift",
        ])

        // Assert
        #expect(result.standardOutput.contains("| Calc | 1 | 0 | 0 | 1 | 0 | 0 |\n"))
        #expect(result.standardOutput.hasPrefix("survivors:\nsummary:\n"))
        #expect(result.status == 0)
    }

    /// Each of the seven operators makes its mutant of the one fixture that holds a site of each, listed in line order
    /// without changing the file.
    @Test func everyOperatorMakesItsMutantOfAFixture() async throws {
        // Arrange
        let root = try MutationRoot.make(["Sources/Calc/Ledger.swift": MutationFixture.ledger])

        // Act
        let result = try await root.mutate(["--list", "--per-file", "20", "Sources/Calc/Ledger.swift"])

        // Assert
        #expect(
            result.standardOutput == """
                Sources/Calc/Ledger.swift:8: skip-cancellation: `try Task.checkCancellation()` removed
                Sources/Calc/Ledger.swift:9: negate-condition: `if value > 0 {` -> `if !(value > 0) {`
                Sources/Calc/Ledger.swift:9: swap-comparison: `if value > 0 {` -> `if value >= 0 {`
                Sources/Calc/Ledger.swift:10: drop-write: `try txn.execute(value)` removed
                Sources/Calc/Ledger.swift:12: delete-statement: `rows.append(value)` removed
                Sources/Calc/Ledger.swift:13: delete-statement: `await first()` removed
                Sources/Calc/Ledger.swift:13: reorder-awaits: `await first() / await second()` -> `await second() / await first()`
                Sources/Calc/Ledger.swift:14: delete-statement: `await second()` removed
                Sources/Calc/Ledger.swift:15: return-early-or-default: `return rows.count >= 1` -> `return false`
                Sources/Calc/Ledger.swift:15: swap-comparison: `return rows.count >= 1` -> `return rows.count > 1`
                Sources/Calc/Ledger.swift:19: return-early-or-default: `mutating func clear() {` -> `mutating func clear() { if true { return }`
                Sources/Calc/Ledger.swift:20: delete-statement: `rows = []` removed

                """)
        #expect(try root.bytes("Sources/Calc/Ledger.swift") == Data(MutationFixture.ledger.utf8))
        #expect(result.status == 0)
    }

    /// Deleting the call of a one-line switch arm leaves `break` in its place, so the switch stays exhaustive and the
    /// mutant compiles.
    @Test func deleteStatementLeavesBreakInAOneLineSwitchArm() async throws {
        // Arrange
        let root = try MutationRoot.make(["Sources/Calc/Dispatch.swift": MutationFixture.dispatch])

        // Act
        let result = try await root.mutate(["--list", "--per-file", "20", "Sources/Calc/Dispatch.swift"])

        // Assert
        #expect(
            result.standardOutput == """
                Sources/Calc/Dispatch.swift:3: delete-statement: `case .agent: AgentRole.run()` -> `case .agent: break`
                Sources/Calc/Dispatch.swift:4: delete-statement: `case .app: AppRole.run()` -> `case .app: break`

                """)
        #expect(result.status == 0)
    }

    /// A signature over several lines gives its return type to the `return` it holds, a protocol's requirement opens no
    /// body, and a comparison in a `where` clause is never swapped: those mutants would not compile.
    @Test func operatorsReadMultiLineSignaturesAndLeaveDeclarationsAlone() async throws {
        // Arrange
        let root = try MutationRoot.make(["Sources/Calc/Scopes.swift": MutationFixture.scopes])

        // Act
        let result = try await root.mutate(["--list", "--per-file", "20", "Sources/Calc/Scopes.swift"])

        // Assert
        #expect(
            result.standardOutput == """
                Sources/Calc/Scopes.swift:14: return-early-or-default: `return values.first { $0 == value }` -> `return nil`
                Sources/Calc/Scopes.swift:14: swap-comparison: `return values.first { $0 == value }` -> `return values.first { $0 != value }`
                Sources/Calc/Scopes.swift:20: return-early-or-default: `func reset() {` -> `func reset() { if true { return }`
                Sources/Calc/Scopes.swift:21: delete-statement: `log()` removed

                """)
        #expect(result.status == 0)
    }

    /// Skipping a cancellation guard removes the guard with its whole else block, and a cancellation read in an `if`
    /// becomes `false` there; each mutant is in place while its tests run.
    @Test func cancellationMutantsRemoveTheGuardWithItsElseBlock() async throws {
        // Arrange
        let root = try MutationRoot.make(["Sources/Calc/Cancel.swift": MutationFixture.cancel])

        // Act
        let result = try await root.mutate([
            "--no-baseline", "--per-file", "20", "--operators", "skip-cancellation", "--build-command", "true",
            "--test-command", "cat \"$MUTATE_FILE\" >> \"$MUTATE_ROOT/seen.txt\"", "Sources/Calc/Cancel.swift",
        ])

        // Assert
        let seen = try String(contentsOf: root.url.appending(path: "seen.txt"), encoding: .utf8)
        let withoutGuard = MutationFixture.cancel.replacingOccurrences(
            of: "        guard !Task.isCancelled else {\n            return\n        }\n", with: "        \n\n\n")
        let withoutRead = MutationFixture.cancel.replacingOccurrences(of: "if Task.isCancelled || stopped", with: "if false || stopped")
        #expect(seen == withoutGuard + withoutRead)
        #expect(try root.bytes("Sources/Calc/Cancel.swift") == Data(MutationFixture.cancel.utf8))
        #expect(result.status == 1)
    }

    /// One seed picks the same mutants on every run and as many per file as asked, taking the operators in turn; another
    /// seed picks others.
    @Test func samplingPicksTheSameMutantsForOneSeed() async throws {
        // Arrange
        let root = try MutationRoot.make(["Sources/Calc/Ledger.swift": MutationFixture.ledger])
        let sample = ["--list", "--per-file", "3", "Sources/Calc/Ledger.swift"]

        // Act
        let first = try await root.mutate(sample + ["--seed", "7"])
        let again = try await root.mutate(sample + ["--seed", "7"])
        let other = try await root.mutate(sample + ["--seed", "8"])

        // Assert
        let picked = first.standardOutput.split(separator: "\n")
        let operators = Set(picked.map { $0.split(separator: ":")[2].trimmingCharacters(in: .whitespaces) })
        #expect(picked.count == 3)
        #expect(operators.count == 3)
        #expect(again.standardOutput == first.standardOutput)
        #expect(other.standardOutput != first.standardOutput)
    }

    /// A file named beside its target is sampled whatever the target's draw picks, and the draw stays the one the
    /// target gives without the name, so a rerun of a sample with a survivor's file named repeats that sample.
    @Test func namedFileIsSampledBesideTheDrawOfItsTarget() async throws {
        // Arrange
        let root = try MutationRoot.make([
            "Sources/Calc/Calc.swift": MutationFixture.calc, "Sources/Calc/Rate.swift": MutationFixture.rate,
        ])
        let draw = ["--list", "--target", "Calc", "--files-per-target", "1", "--seed", "1"]
        let alone = try await root.mutate(draw)
        let drawn = alone.standardOutput.split(separator: "\n").map(String.init)
        let other = drawn.first?.hasPrefix("Sources/Calc/Calc.swift:") == true ? "Sources/Calc/Rate.swift" : "Sources/Calc/Calc.swift"

        // Act
        let named = try await root.mutate(draw + [other])

        // Assert
        let listed = named.standardOutput.split(separator: "\n").map(String.init)
        #expect(drawn.count == 1)
        #expect(listed.count == 2)
        #expect(listed.contains(drawn.first ?? "none"))
        #expect(listed.contains { $0.hasPrefix(other + ":") })
        #expect(named.status == 0)
    }

    /// After a run over two files every file holds its original bytes and the journal is empty, although each
    /// mutant was in place while its tests ran (the test command copies what it saw).
    @Test func mutationRunnerRestoresEveryFileItChanged() async throws {
        // Arrange
        let root = try MutationRoot.make([
            "Sources/Calc/Calc.swift": MutationFixture.calc, "Sources/Calc/Rate.swift": MutationFixture.rate,
        ])

        // Act
        let result = try await root.mutate([
            "--per-file", "2", "--build-command", "true",
            "--test-command", "cat \"$MUTATE_FILE\" >> \"$MUTATE_ROOT/seen.txt\"",
            "Sources/Calc/Calc.swift", "Sources/Calc/Rate.swift",
        ])

        // Assert
        let seen = try String(contentsOf: root.url.appending(path: "seen.txt"), encoding: .utf8)
        #expect(seen.contains("return age > 18"))
        #expect(seen.contains("return rate >= limit"))
        #expect(try root.bytes("Sources/Calc/Calc.swift") == Data(MutationFixture.calc.utf8))
        #expect(try root.bytes("Sources/Calc/Rate.swift") == Data(MutationFixture.rate.utf8))
        #expect(!root.exists(".build/mutate/journal/index.json"))
        #expect(result.status == 1)
    }

    /// A run killed with SIGKILL while a mutant is in place leaves the file changed and its original in the journal;
    /// `--restore` puts the original back byte for byte and empties the journal.
    @Test func mutationRunnerRestoresEveryFileItChangedWhenKilled() async throws {
        // Arrange
        let root = try MutationRoot.make(["Sources/Calc/Calc.swift": MutationFixture.calc])

        // Act
        let killed = try await root.mutate([
            "--operators", "swap-comparison", "--no-baseline", "--build-command", "true",
            "--test-command", "kill -KILL \"$MUTATE_RUNNER_PID\"", "Sources/Calc/Calc.swift",
        ])
        let leftBehind = try root.bytes("Sources/Calc/Calc.swift")
        let journalled = root.exists(".build/mutate/journal/index.json")
        let restored = try await root.mutate(["--restore"])

        // Assert
        #expect(killed.status == 9)
        #expect(leftBehind != Data(MutationFixture.calc.utf8))
        #expect(journalled)
        #expect(restored.standardError == "mutate: restored Sources/Calc/Calc.swift, which a killed run left changed\n")
        #expect(try root.bytes("Sources/Calc/Calc.swift") == Data(MutationFixture.calc.utf8))
        #expect(!root.exists(".build/mutate/journal/index.json"))
        #expect(restored.status == 0)
    }

    /// A file that changed after a killed run left its mutant in it (an edit, a checkout, a merge) is never overwritten
    /// with the journalled original: `--list` and `--restore` refuse with status 3 and name the file, which keeps its
    /// new bytes, and the journal keeps its entry.
    @Test func mutationRunnerLeavesAFileThatChangedAfterAKilledRun() async throws {
        // Arrange
        let root = try MutationRoot.make(["Sources/Calc/Calc.swift": MutationFixture.calc])
        let killed = try await root.mutate([
            "--operators", "swap-comparison", "--no-baseline", "--build-command", "true",
            "--test-command", "kill -KILL \"$MUTATE_RUNNER_PID\"", "Sources/Calc/Calc.swift",
        ])
        try root.write("Sources/Calc/Calc.swift", MutationFixture.rate)

        // Act
        let listed = try await root.mutate(["--list", "Sources/Calc/Calc.swift"])
        let restored = try await root.mutate(["--restore"])

        // Assert
        #expect(killed.status == 9)
        #expect(
            listed.standardError
                == "mutate: the journal holds Sources/Calc/Calc.swift, which a stopped run left with a mutant in it; --list changes nothing, so run --restore first\n"
        )
        #expect(listed.status == 3)
        #expect(
            restored.standardError.hasPrefix(
                "mutate: Sources/Calc/Calc.swift no longer holds the mutant the runner put in it, so it is left as it is"))
        #expect(restored.status == 3)
        #expect(try root.bytes("Sources/Calc/Calc.swift") == Data(MutationFixture.rate.utf8))
        #expect(root.exists(".build/mutate/journal/index.json"))
    }

    /// SIGTERM while a mutant's tests run ends the run with 143 after the file is back.
    @Test func mutationRunnerStoppedBySignalRestoresBeforeItExits() async throws {
        // Arrange
        let root = try MutationRoot.make(["Sources/Calc/Calc.swift": MutationFixture.calc])

        // Act
        let stopped = try await root.mutate([
            "--operators", "swap-comparison", "--no-baseline", "--build-command", "true",
            "--test-command", "kill -TERM \"$MUTATE_RUNNER_PID\"", "Sources/Calc/Calc.swift",
        ])

        // Assert
        #expect(stopped.status == 143)
        #expect(stopped.standardError.contains("mutate: stopped by signal 15\n"))
        #expect(try root.bytes("Sources/Calc/Calc.swift") == Data(MutationFixture.calc.utf8))
        #expect(!root.exists(".build/mutate/journal/index.json"))
    }

    /// A path outside the repository's `Sources/` (named with `..`, or reached through a symbolic link), a report
    /// outside the repository and a build folder outside it are refused with the usage status, and the file outside
    /// stays as it was; the commands of a run get a TMPDIR inside the repository.
    @Test func mutationRunnerStaysInTheRepository() async throws {
        // Arrange
        let root = try MutationRoot.make(["Sources/Calc/Calc.swift": MutationFixture.calc])
        let outside = root.url.deletingLastPathComponent().appending(path: "Outside.swift")
        try Data(MutationFixture.rate.utf8).write(to: outside)
        try FileManager.default.createSymbolicLink(
            at: root.url.appending(path: "Sources/Calc/Linked.swift"), withDestinationURL: outside)
        let outsidePath = outside.resolvingSymlinksInPath().path(percentEncoded: false)

        // Act
        let named = try await root.mutate(["--list", "../Outside.swift"])
        let linked = try await root.mutate(["--list", "Sources/Calc/Linked.swift"])
        let folder = try await root.mutate(["--list", "Sources/Calc"])
        let report = try await root.mutate(["--report", outsidePath + ".json", "Sources/Calc/Calc.swift"])
        let scratch = try await root.mutate(["--scratch-path", outsidePath + "-build", "Sources/Calc/Calc.swift"])
        let run = try await root.mutate([
            "--operators", "swap-comparison", "--build-command", "true",
            "--test-command", "printf '%s' \"$TMPDIR\" > \"$MUTATE_ROOT/tmpdir.txt\"", "Sources/Calc/Calc.swift",
        ])

        // Assert
        #expect(named.status == 64)
        #expect(named.standardError.contains("../Outside.swift is outside"))
        #expect(linked.status == 64)
        #expect(folder.status == 64)
        #expect(folder.standardError.contains("Sources/Calc/Linked.swift resolves outside"))
        #expect(report.status == 64)
        #expect(scratch.status == 64)
        #expect(try Data(contentsOf: outside) == Data(MutationFixture.rate.utf8))
        let temporary = try String(contentsOf: root.url.appending(path: "tmpdir.txt"), encoding: .utf8)
        #expect(temporary == root.path + "/.build/mutate/tmp/")
        #expect(run.status == 1)
    }
}
