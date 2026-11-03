import FabricTestScratchTesting
import Foundation
import Testing

/// The messages of the measurement, run-marker and task-group-loop rules, as the fixtures' findings print them.
enum MeasurementMessage {
    /// L20 on a footprint, heap or rusage reading.
    static func reading(_ name: String) -> String {
        "\(name) reads a footprint, the heap or rusage in test code; assert an exact count instead (docs/TESTING.md rule 3), or report the reading from a *ReportTests suite or FabricBench"
    }

    /// L20 on a measuring tool.
    static func tool(_ name: String) -> String {
        "\(name) measures a process from test code; assert an exact count instead (docs/TESTING.md rule 3), or report the reading from a *ReportTests suite or FabricBench"
    }

    /// L20 on stopwatch timing.
    static func stopwatch(_ name: String) -> String {
        "\(name) times test code; assert a deterministic work count instead (docs/TESTING.md rule 4), or report the time from a *ReportTests suite or FabricBench"
    }

    /// L20 on a suite named for a measurement.
    static func suite(_ name: String) -> String {
        "suite \(name) is named for a budget, soak, footprint or long run; gating tests assert exact counts (docs/TESTING.md rules 3 and 4), and measurements go to a *ReportTests suite or FabricBench"
    }

    /// L21 on a `.timeLimit` trait.
    static func timeLimit(on name: String) -> String {
        ".timeLimit trait on \(name): the runner's no-progress watchdog is the only hang guard (docs/TESTING.md section 2, Waiting)"
    }

    /// L21 on a condition trait outside the allowlist.
    static func gate(_ kind: String, on name: String) -> String {
        ".\(kind)(if:) on \(name) outside scripts/allow/L21.txt: an environment gate is allowed only for an opt-in suite, so every run runs the test (docs/TESTING.md section 3)"
    }

    /// L21 on a quiet-machine or run-alone marker.
    static func marker(_ name: String) -> String {
        "\(name) marks a run that needs a quiet machine or to run alone; tests pass at any load and width (docs/TESTING.md rule 1)"
    }

    /// L21 on a run-marker tag.
    static func tag(_ name: String) -> String {
        "tag .\(name) marks a run that needs a quiet machine, to run alone or for long; tests pass at any load and width (docs/TESTING.md rule 1)"
    }

    /// L21 on `--no-parallel` in scripts/test.sh.
    static let serial =
        "--no-parallel outside the serial flag of cost (COST_SERIAL): suites run at the default width, and only cost measures serially (docs/TESTING.md rule 6)"

    /// L22 on a loop over an async sequence that never drains its group.
    static func asyncLoop(_ call: String, in function: String, remedy: TaskGroupRemedy) -> String {
        "`\(call)` in \(function), in a loop of a non-discarding task group that the loop never drains (next()/waitForAll()): every ended child stays allocated until the group ends; \(remedy.text)"
    }

    /// L22 on any other loop of a group that is never drained.
    static func boundedLoop(_ call: String, in function: String, remedy: TaskGroupRemedy) -> String {
        "`\(call)` in \(function), in a loop of a non-discarding task group whose body never drains it (next()/waitForAll()/for await in the group): \(remedy.text)"
    }
}

/// The discarding group an L22 finding tells the reader to use, which depends on whether L23 refuses raw groups in
/// the file.
enum TaskGroupRemedy {
    /// Sources/ outside Sources/FabricCore/Time/: the tracked discarding group of BB 3.7.
    case tracked
    /// Tests/ and the time kernel: the standard discarding group.
    case plain

    /// The remedy as the finding prints it.
    var text: String {
        switch self {
        case .tracked: "use withTrackedDiscardingTaskGroup (BB 3.7, CR-W13-14)"
        case .plain: "use withDiscardingTaskGroup (BB CR-W13-14)"
        }
    }
}

/// One violating fixture root of L20, L21 or L22 with every finding its rule must print, in order.
struct MeasurementFixture: Sendable, CustomTestStringConvertible {
    /// The rule id.
    let rule: String
    /// The fixture folder under `Fixtures/lint/<rule>/`.
    let name: String
    /// The findings, each `<path>:<line>: <message>` without the rule id.
    let findings: [String]

    /// The name shown in the test report.
    var testDescription: String { "\(rule)/\(name)" }

    /// The exact standard output of the rule on the fixture.
    var output: String { findings.map { "\(rule) \($0)\n" }.joined() }

    /// Every violating fixture of the three rules.
    static let all: [MeasurementFixture] = [
        MeasurementFixture(rule: "L20", name: "bad-budget-suite", findings: [
            "Tests/FabricSyncTests/SyncBudgetTests.swift:4: \(MeasurementMessage.suite("SyncBudgetTests"))",
            "Tests/FabricSyncTests/SyncBudgetTests.swift:14: \(MeasurementMessage.suite("ArchiveLongTests"))",
        ]),
        MeasurementFixture(rule: "L20", name: "bad-footprint-reading", findings: [
            "Tests/FabricCoreTests/GrowthTests.swift:7: \(MeasurementMessage.reading("rusage_info_v4"))",
            "Tests/FabricCoreTests/GrowthTests.swift:10: \(MeasurementMessage.reading("proc_pid_rusage"))",
            "Tests/FabricCoreTests/GrowthTests.swift:10: \(MeasurementMessage.reading("RUSAGE_INFO_V4"))",
            "Tests/FabricCoreTests/GrowthTests.swift:12: \(MeasurementMessage.reading("ri_phys_footprint"))",
        ]),
        MeasurementFixture(rule: "L20", name: "bad-heap-in-support", findings: [
            "Sources/FabricTestHarness/Process/HeapProbe.swift:4: \(MeasurementMessage.reading("OwnHeap"))",
            "Sources/FabricTestHarness/Process/HeapProbe.swift:7: \(MeasurementMessage.tool("/usr/bin/footprint"))",
        ]),
        MeasurementFixture(rule: "L20", name: "bad-stopwatch", findings: [
            "Tests/FabricStoreTests/CommitTimingTests.swift:8: \(MeasurementMessage.stopwatch("Stopwatch"))",
            "Tests/FabricStoreTests/CommitTimingTests.swift:10: \(MeasurementMessage.stopwatch("measure"))",
        ]),
        MeasurementFixture(rule: "L21", name: "bad-allocator-mode", findings: [
            "Tests/FabricSystemTests/AllocatorTests.swift:7: MallocSpaceEfficient picks an allocator mode for a footprint reading; gating tests assert exact counts (docs/TESTING.md rule 3)",
        ]),
        MeasurementFixture(rule: "L21", name: "bad-environment-gate", findings: [
            "Tests/FabricUITests/WindowTests.swift:7: \(MeasurementMessage.gate("disabled", on: "windowOpensWithTheLastRoom"))",
        ]),
        MeasurementFixture(rule: "L21", name: "bad-no-parallel", findings: [
            "scripts/test.sh:6: \(MeasurementMessage.serial)",
        ]),
        MeasurementFixture(rule: "L21", name: "bad-proxy-profile", findings: [
            "Sources/FabricTestHarness/Environment/HarnessEnvironment.swift:8: FABRIC_PROXY_PROFILE: whole-suite proxy profile sweeps do not exist; parameterise the test over ServerFace (docs/TESTING.md rule 7)",
        ]),
        MeasurementFixture(rule: "L21", name: "bad-run-alone", findings: [
            "Tests/FabricStoreTests/VacuumTests.swift:6: \(MeasurementMessage.tag("quiet"))",
            "Tests/FabricStoreTests/VacuumTests.swift:10: \(MeasurementMessage.tag("alone"))",
            "Tests/FabricStoreTests/VacuumTests.swift:12: \(MeasurementMessage.marker("quietMachine"))",
            "Tests/FabricStoreTests/VacuumTests.swift:12: \(MeasurementMessage.marker("FABRIC_QUIET"))",
            "Tests/FabricStoreTests/VacuumTests.swift:15: \(MeasurementMessage.marker("quietMachine"))",
        ]),
        MeasurementFixture(rule: "L21", name: "bad-time-limit-one-minute", findings: [
            "Tests/FabricSyncTests/RoomListTests.swift:5: \(MeasurementMessage.timeLimit(on: "roomsAreListedInOrder"))",
        ]),
        MeasurementFixture(rule: "L21", name: "bad-time-limit-suite", findings: [
            "Tests/FabricSystemTests/HandoverSystemTests.swift:6: \(MeasurementMessage.timeLimit(on: "HandoverSystemTests"))",
        ]),
        MeasurementFixture(rule: "L22", name: "bad-control-loop", findings: [
            "Sources/FabricHost/Launch/HostProcess.swift:12: \(MeasurementMessage.asyncLoop("group.addTask", in: "readControl", remedy: .tracked))",
        ]),
        MeasurementFixture(rule: "L22", name: "bad-drained-after-the-stream", findings: [
            "Sources/FabricMCP/Session/MCPServer.swift:8: \(MeasurementMessage.asyncLoop("tasks.addTask", in: "run", remedy: .tracked))",
        ]),
        MeasurementFixture(rule: "L22", name: "bad-fan-out-never-drained", findings: [
            "Tests/FabricMediaTests/DecodeGateTests.swift:11: \(MeasurementMessage.boundedLoop("group.addTaskUnlessCancelled", in: "everyWaiterIsAdmitted", remedy: .plain))",
        ]),
        MeasurementFixture(rule: "L22", name: "bad-inferred-group", findings: [
            "Sources/FabricRuntime/EventRelay.swift:15: \(MeasurementMessage.asyncLoop("group.addTask", in: "relay", remedy: .tracked))",
        ]),
        MeasurementFixture(rule: "L22", name: "bad-throwing-while-await", findings: [
            "Sources/FabricNet/Pump.swift:8: \(MeasurementMessage.asyncLoop("group.addTask", in: "forward", remedy: .tracked))",
        ]),
        MeasurementFixture(rule: "L22", name: "bad-tracked-group", findings: [
            "Sources/FabricCore/Time/Ticker.swift:7: \(MeasurementMessage.asyncLoop("group.addTask", in: "fire", remedy: .plain))",
            "Sources/FabricMCP/Session/ConnectionServer.swift:8: \(MeasurementMessage.asyncLoop("group.addTask", in: "run", remedy: .tracked))",
            "Sources/FabricMCP/Session/ConnectionServer.swift:17: \(MeasurementMessage.boundedLoop("group.addTaskUnlessCancelled", in: "answer", remedy: .tracked))",
        ]),
    ]
}

/// The measurement rule L20, the run-marker rule L21 and the task-group-loop rule L22 (docs/TESTING.md section 3):
/// the exact findings of each violating fixture, and the symbols through which allowlist and debt entries lift one
/// trait, one runner line or one function at a time.
@Suite(.scratchDirectory)
struct LintMeasurementRuleTests {
    /// Each violating fixture yields exactly its findings, in order, with the rule's exit status; a check that
    /// stopped firing, fired twice or named the wrong line or symbol changes the output.
    @Test(arguments: MeasurementFixture.all)
    func measurementRulePrintsExactlyTheFindingsOfItsFixture(fixture: MeasurementFixture) async throws {
        // Arrange
        let root = try Tooling.copyToScratch(
            Tooling.lintFixtures.appending(path: "\(fixture.rule)/\(fixture.name)", directoryHint: .isDirectory))

        // Act
        let result = try await Tooling.run(Tooling.script("lint.sh"), arguments: ["--root", root.path(), "--rules", fixture.rule])

        // Assert
        #expect(result.standardOutput == fixture.output)
        #expect(result.status == 1)
    }

    /// A debt entry for one test's time limit lifts that trait only: a time limit added to another test of the same
    /// file is a finding, so the debt of a file cannot grow behind an entry.
    @Test func timeLimitDebtEntryLiftsOnlyTheTraitOfItsOwnTest() async throws {
        // Arrange
        let root = try LintRoot.make()
        try root.write(
            "Tests/FabricSyncTests/RoomTests.swift",
            """
            import Testing

            struct RoomTests {
                @Test(.timeLimit(.minutes(4))) func older() {}

                @Test(.timeLimit(.minutes(1))) func newer() {}
            }

            """)
        try root.write(
            "scripts/debt/L21.txt", "Tests/FabricSyncTests/RoomTests.swift:older  # E-WATCHDOG: per-test time limit\n")

        // Act
        let result = try await root.lint(["--rules", "L21"])

        // Assert
        #expect(
            result.standardOutput == "L21 Tests/FabricSyncTests/RoomTests.swift:6: \(MeasurementMessage.timeLimit(on: "newer"))\n")
        #expect(result.status == 1)
    }

    /// A debt entry for the runner's `bench` case lifts that case's serial run only: `--no-parallel` in another case
    /// is a finding, and the serial flag of `cost` is none.
    @Test func runnerDebtEntryLiftsOnlyItsOwnCase() async throws {
        // Arrange
        let root = try LintRoot.make()
        try root.write("Tests/FabricCoreTests/CoreTests.swift", "import Testing\n")
        try root.write(
            "scripts/test.sh",
            """
            #!/usr/bin/env bash
            COST_SERIAL=(--no-parallel)
            run_suite() {
                case "$1" in
                    bench)
                        swift test --filter Budget --no-parallel ;;
                    system) swift test --filter System --no-parallel ;;
                esac
            }

            """)
        try root.write("scripts/debt/L21.txt", "scripts/test.sh:bench  # P-BENCH-REPORT: serial Budget run of bench\n")

        // Act
        let result = try await root.lint(["--rules", "L21"])

        // Assert
        #expect(result.standardOutput == "L21 scripts/test.sh:7: \(MeasurementMessage.serial)\n")
        #expect(result.status == 1)
    }

    /// A debt entry for one function's task-group loop lifts that function only: the same loop in another function
    /// of the file is a finding.
    @Test func taskGroupDebtEntryLiftsOnlyTheFunctionItNames() async throws {
        // Arrange
        let root = try LintRoot.make()
        let loop = """
                await withTaskGroup(of: Void.self) { group in
                    for await line in lines {
                        group.addTask { _ = line }
                    }
                }
            """
        try root.write(
            "Sources/FabricMCP/Server.swift",
            "enum Server {\n    static func serve(_ lines: AsyncStream<String>) async {\n\(loop)\n    }\n\n"
                + "    static func relay(_ lines: AsyncStream<String>) async {\n\(loop)\n    }\n}\n")
        try root.write("scripts/debt/L22.txt", "Sources/FabricMCP/Server.swift:serve  # C-AGENT: plain task group loop\n")

        // Act
        let result = try await root.lint(["--rules", "L22"])

        // Assert
        #expect(
            result.standardOutput
                == "L22 Sources/FabricMCP/Server.swift:13: \(MeasurementMessage.asyncLoop("group.addTask", in: "relay", remedy: .tracked))\n")
        #expect(result.status == 1)
    }

    /// An allowlisted opt-in gate lifts the gate of its own suite only: a second condition trait in the same file
    /// is a finding.
    @Test func gateAllowlistEntryLiftsOnlyTheSuiteItNames() async throws {
        // Arrange
        let root = try LintRoot.make()
        try root.write(
            "Tests/FabricAccountTests/KeychainTests.swift",
            """
            import Foundation
            import Testing

            @Suite(.enabled(if: ProcessInfo.processInfo.environment["FABRIC_OPT_IN_SUITE"] == "keychain"))
            struct KeychainTests {
                @Test(.disabled(if: ProcessInfo.processInfo.environment["CI"] != nil)) func itemSurvives() {}
            }

            """)
        try root.write(
            "scripts/allow/L21.txt", "Tests/FabricAccountTests/KeychainTests.swift:KeychainTests  # opt-in keychain suite\n")

        // Act
        let result = try await root.lint(["--rules", "L21"])

        // Assert
        #expect(
            result.standardOutput
                == "L21 Tests/FabricAccountTests/KeychainTests.swift:6: \(MeasurementMessage.gate("disabled", on: "itemSurvives"))\n")
        #expect(result.status == 1)
    }

    /// With `--changed`, the runner is judged only when it differs from the base: a branch that changed a test file
    /// but not scripts/test.sh is not blamed for the runner's old serial line.
    @Test func changedRunOnlyJudgesTheRunnerWhenItChanged() async throws {
        // Arrange
        let root = try LintRoot.make()
        try root.write("Tests/FabricCoreTests/CoreTests.swift", "import Testing\n")
        try root.write("scripts/test.sh", "#!/usr/bin/env bash\nswift test --no-parallel\n")
        try await root.git(["init", "-q", "-b", "develop"])
        try await root.git(["add", "-A"])
        try await root.git(["commit", "-q", "-m", "base"])
        try await root.git(["checkout", "-q", "-b", "work"])
        try root.write("Tests/FabricCoreTests/CoreTests.swift", "import Testing\n\n@Test(.timeLimit(.minutes(1))) func core() {}\n")

        // Act
        let result = try await root.lint(["--rules", "L21", "--changed", "--base", "develop"])

        // Assert
        #expect(result.standardOutput == "L21 Tests/FabricCoreTests/CoreTests.swift:3: \(MeasurementMessage.timeLimit(on: "core"))\n")
        #expect(result.status == 1)
    }
}
