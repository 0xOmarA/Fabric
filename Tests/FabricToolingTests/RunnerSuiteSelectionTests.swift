import FabricTestScratchTesting
import Foundation
import Testing

/// The tests a name-selected suite of `scripts/test.sh` actually runs: the runner's `--filter` and `--skip` arguments,
/// taken from `--print-calls`, are evaluated the way Swift Testing evaluates them (``SwiftTestingSelection``)
/// over IDs of real tests of this repository, so a selector that catches more than its convention is caught here
/// rather than by a suite that silently never runs a test.
@Suite(.scratchDirectory)
struct RunnerSuiteSelectionTests {
    /// W6.1's acceptance test, its regression test and W3.1's wake test hold `LongPoll` in their names, and a suite
    /// whose type name ends in `LongTests` is an ordinary integration suite now that no `long` suite exists: the
    /// integration suite runs every one of them, so no test falls between two suites.
    @Test func integrationSuiteRunsEveryIntegrationTestMentioningLong() async throws {
        // Arrange
        let suite = "integration"

        // Act
        let selection = try await RunnerSelection.of(suite)

        // Assert
        #expect(SampleTests.integration.filter(selection.selects) == SampleTests.integration)
    }

    /// The other target suites keep every test of their target whose name, file or suite mentions `Long`, a suite
    /// whose type name ends in `LongTests` included.
    @Test(arguments: [
        TargetSuite(suite: "interop", module: "FabricInteropTests"),
        TargetSuite(suite: "system", module: "FabricSystemTests"),
    ])
    func targetSuiteKeepsEveryTestMentioningLong(target: TargetSuite) async throws {
        // Arrange
        let candidates = [
            TestID(module: target.module, suites: ["HandoverTests"], function: "staleLongPollIsDropped()", file: "LongPollTests.swift"),
            TestID(module: target.module, suites: ["AgentCensusLongTests"], function: "agentHoldsTenTimers()", file: "AgentCensus.swift"),
        ]

        // Act
        let selection = try await RunnerSelection.of(target.suite)

        // Assert
        #expect(candidates.filter(selection.selects) == candidates)
    }

    /// No test is named for a wall-clock budget any more (lint L20), and each budget's counted test runs in its
    /// target's suite: every target suite runs a test of its target whatever its name mentions, `Budget` included, so
    /// no counted test falls out of every suite the way the Budget suites' functional clauses once did.
    @Test(arguments: [
        TargetSuite(suite: "integration", module: "FabricIntegrationTests"),
        TargetSuite(suite: "interop", module: "FabricInteropTests"),
        TargetSuite(suite: "system", module: "FabricSystemTests"),
        TargetSuite(suite: "ui", module: "FabricUITests"),
        TargetSuite(suite: "ui", module: "FabricAppRoleTests"),
        TargetSuite(suite: "design", module: "FabricDesignTests"),
        TargetSuite(suite: "unit", module: "FabricSyncTests"),
    ])
    func targetSuiteRunsTestsNamedForABudgetWithTheOthers(target: TargetSuite) async throws {
        // Arrange
        /* The design suite runs the suites its shards name (scripts/design-shards.txt, W14.17), so its two tests are in
           shard suites; every other target suite selects its whole module. */
        let sharded = target.suite == "design"
        let plain = TestID(
            module: target.module, suites: [sharded ? "DesignSceneTests" : "ReconcilerOrderTests"],
            function: "addsPendingRowsRingFirst()", file: "ReconcilerOrderTests.swift")
        let budgetNamed = TestID(
            module: target.module, suites: [sharded ? "DesignCorpusTests" : "ReconcilerBudgetCountTests"],
            function: "reconcilerPassStepsStayWithinTheBudgetRows()", file: "ReconcilerBudgetCountTests.swift")

        // Act
        let selections = try await RunnerCalls.printed(target.suite).map { try SwiftTestingSelection(words: $0.arguments) }

        // Assert
        #expect([plain, budgetNamed].filter { test in selections.contains { $0.selects(test) } } == [plain, budgetNamed])
    }

    /// No call of any suite selects or skips by the word Budget (run-17 E-RUNNER-FINAL): the word names no suite of
    /// its own, so a pattern holding it could only hide tests from every suite.
    @Test func noSuiteCallSelectsOrSkipsByTheWordBudget() async throws {
        // Arrange
        let suites = ["unit", "integration", "interop", "calls", "system", "ui", "locale", "design", "all", "cost"]

        // Act
        var arguments: [String] = []
        for suite in suites {
            arguments += try await RunnerCalls.printed(suite).flatMap(\.arguments)
        }

        // Assert
        #expect(arguments.contains("--skip"))
        #expect(arguments.filter { $0.localizedCaseInsensitiveContains("budget") } == [])
    }

    /// `unit` keeps every library test whose name, file or suite mentions `Long`: with no `long` suite to take
    /// them, a library suite whose type name ends in `LongTests` is the library's own.
    @Test func unitSuiteKeepsEveryLibraryTestMentioningLong() async throws {
        // Arrange
        let longNamedSuite = TestID(
            module: "FabricSyncTests", suites: ["CatchUpLongTests"], function: "millionEventsReadTenPages()", file: "CatchUp.swift")
        let candidates = SampleTests.library + [longNamedSuite]

        // Act
        let selection = try await RunnerSelection.of("unit")

        // Assert
        #expect(candidates.filter(selection.selects) == candidates)
    }

    /// The `long` suite is gone, so asking for it is refused like
    /// any other unknown suite instead of building and running nothing.
    @Test func longSuiteIsRefusedAsAnUnknownSuite() async throws {
        // Arrange
        let repository = try await RunnerStandIns.make()
        defer { try? FileManager.default.removeItem(at: repository.scratch) }

        // Act
        let result = try await Tooling.run(repository.runner, arguments: ["long"], environment: repository.environment)

        // Assert
        #expect(result.status == 1)
        #expect(result.standardError.contains("test.sh: unknown suite long"))
        #expect(try repository.lines(of: repository.swiftLog).isEmpty)
    }

    /// `ui` runs the interface tests of both targets, FabricUITests and the app role's FabricAppRoleTests (its
    /// scenes, composition and settings panes, a test whose name mentions `Calls` among them), and nothing of a
    /// library or another target.
    @Test func uiSuiteRunsTheUITargetAndTheAppRoleTarget() async throws {
        // Arrange
        let interface = [SampleTests.uiPlain] + SampleTests.appRole
        let others = SampleTests.library + SampleTests.mentioningCalls + [SampleTests.integrationPlain, SampleTests.designRender]
        let candidates = interface + others

        // Act
        let selection = try await RunnerSelection.of("ui")

        // Assert
        #expect(candidates.filter(selection.selects) == interface)
    }

    /// `unit` leaves the app role's tests to `ui`, so none of them runs twice in `all`, and keeps the library tests.
    @Test func unitSuiteLeavesTheAppRoleTargetToTheUISuite() async throws {
        // Arrange
        let suite = "unit"

        // Act
        let selection = try await RunnerSelection.of(suite)

        // Assert
        #expect((SampleTests.appRole + SampleTests.library).filter(selection.selects) == SampleTests.library)
    }

    /// A filter after `--` narrows `ui` across both of its targets: a test of either target that the filter matches
    /// runs, and a library test of the same name does not.
    @Test func filterAfterSeparatorNarrowsTheUISuiteAcrossBothTargets() async throws {
        // Arrange
        let uiNamesake = TestID(
            module: "FabricUITests", suites: ["SettingsCompositionTests"], function: "generalPaneShowsTheAccount()",
            file: "SettingsCompositionTests.swift")
        let libraryNamesake = TestID(
            module: "FabricPresentationTests", suites: ["SettingsCompositionTests"], function: "panesAreOrdered()",
            file: "SettingsCompositionTests.swift")
        let candidates = SampleTests.appRole + [SampleTests.uiPlain, uiNamesake, libraryNamesake]

        // Act
        let selection = try await RunnerSelection.of("ui", extra: ["--filter", "SettingsComposition"])

        // Assert
        #expect(candidates.filter(selection.selects) == [SampleTests.appRoleSettingsPane, uiNamesake])
    }

    /// A `--filter` after `--` narrows the integration suite to the integration tests it matches: `swift test` ORs
    /// its filters, so passing the pattern on beside the suite's own ran the whole suite plus every other module's
    /// tests the pattern matched.
    @Test(arguments: [["--filter", "SyncEngineYieldTests"], ["--filter=SyncEngineYieldTests"]])
    func filterAfterSeparatorNarrowsTheIntegrationSuite(extra: [String]) async throws {
        // Arrange
        let otherModule = TestID(
            module: "FabricSyncTests", suites: ["SyncEngineYieldTests"], function: "yieldsAtOnce()", file: "SyncEngineYieldTests.swift")

        // Act
        let selection = try await RunnerSelection.of("integration", extra: extra)

        // Assert
        #expect((SampleTests.integration + [otherModule]).filter(selection.selects) == [
            SampleTests.lateLongPoll, SampleTests.integrationPlain,
        ])
    }

    /// `bench` is gone with the wall-clock Budget suites it ran (no `bench` suite; FabricBench runs in
    /// `report`), so asking for it is refused like any other unknown suite instead of building or running anything.
    @Test func benchSuiteIsRefusedAsAnUnknownSuite() async throws {
        // Arrange
        let repository = try await RunnerStandIns.make()
        defer { try? FileManager.default.removeItem(at: repository.scratch) }

        // Act
        let result = try await Tooling.run(repository.runner, arguments: ["bench"], environment: repository.environment)

        // Assert
        #expect(result.status == 1)
        #expect(result.standardError.contains("test.sh: unknown suite bench"))
        #expect(try repository.lines(of: repository.swiftLog).isEmpty)
        #expect(try repository.lines(of: repository.benchLog).isEmpty)
    }

    /// W12.1's C74 and C83 regression test `firstFrameMakesZeroRequestsAndZeroDecryptCalls` and the other library
    /// tests whose names hold `Calls` belong to `unit`; a bare `Calls` selector left them out of every default suite
    /// but `calls`. `unit` still leaves the calls suites (`...CallsTests`) to `calls`.
    @Test func unitSuiteKeepsLibraryTestsMentioningCallsAndLeavesTheCallsSuites() async throws {
        // Arrange
        let suite = "unit"

        // Act
        let selection = try await RunnerSelection.of(suite)

        // Assert
        #expect((SampleTests.mentioningCalls + SampleTests.callsSuite).filter(selection.selects) == SampleTests.mentioningCalls)
    }

    /// `calls` runs every test of a calls suite, nested ones included, and nothing whose name or file merely mentions
    /// `Calls`: not the library tests `unit` runs and not the system test `system` runs.
    @Test func callsSuiteRunsExactlyTheCallsSuites() async throws {
        // Arrange
        let nested = TestID(
            module: "FabricCallMediaTests", suites: ["CallMediaSuite", "GlareCallsTests"],
            function: "glareConverges()", file: "Glare.swift")
        let candidates = SampleTests.mentioningCalls + [SampleTests.systemMentioningCalls] + SampleTests.callsSuite + [nested]

        // Act
        let selection = try await RunnerSelection.of("calls")

        // Assert
        #expect(candidates.filter(selection.selects) == SampleTests.callsSuite + [nested])
    }

    /// `system` and `interop` keep their own tests whose names mention `Calls`, and `interop` drops a calls suite of
    /// its target with every test in it.
    @Test(arguments: [
        TargetSuite(suite: "interop", module: "FabricInteropTests"),
        TargetSuite(suite: "system", module: "FabricSystemTests"),
    ])
    func targetSuiteKeepsTestsMentioningCalls(target: TargetSuite) async throws {
        // Arrange
        let kept = TestID(
            module: target.module, suites: ["CallSystemTests"],
            function: "endedOrExpiredCallsNeverRing(call:)", file: "CallSystemTests.swift")
        let callsSuite = TestID(
            module: target.module, suites: ["NioCallsTests"], function: "nioAnswersAnInvite()", file: "NioCallsTests.swift")
        let expected = target.suite == "interop" ? [kept] : [kept, callsSuite]

        // Act
        let selection = try await RunnerSelection.of(target.suite)

        // Assert
        #expect([kept, callsSuite].filter(selection.selects) == expected)
    }

    /// The design suite (DESIGN.md 4.4, CR-W14-14) runs every test of the design target and no test of another
    /// target. It runs in shards (W14.17), so the tests its calls select together are the suite's.
    @Test func designSuiteRunsEveryTestOfTheDesignTargetAndNoOther() async throws {
        // Arrange
        let candidates = SampleTests.design + [SampleTests.integrationPlain] + SampleTests.library

        // Act
        let selections = try await RunnerCalls.printed("design").map { try SwiftTestingSelection(words: $0.arguments) }

        // Assert
        #expect(candidates.filter { test in selections.contains { $0.selects(test) } } == SampleTests.design)
    }

    /// The design suite runs one `swift test` call per line of scripts/design-shards.txt, in the file's order and
    /// labelled design-<shard>, each selecting only its own shard's suites; `--shard` keeps exactly that shard's call and
    /// `cost design` measures one shard serially (DESIGN.md 4.4 and 5.1, W14.17).
    @Test func designSuiteRunsEachShardInACallOfItsOwn() async throws {
        // Arrange
        let shards = try DesignShards.read()
        let scene = TestID(module: "FabricDesignTests", suites: ["DesignSceneTests"], function: "designSceneEndsQuiescent()", file: "DesignSceneTests.swift")
        let harness = TestID(module: "FabricDesignTests", suites: ["StructureAuditTests"], function: "glassAuditFlagsGlassInContent()", file: "StructureAuditTests.swift")

        // Act
        let every = try await RunnerCalls.printed("design")
        let one = try await RunnerCalls.printed("design", options: ["--shard", "harness"])
        let cost = try await RunnerCalls.printed("cost", options: ["design"])

        // Assert
        #expect(every.map(\.label) == shards.map { "design-\($0.name)" })
        let selections = try every.map { try SwiftTestingSelection(words: $0.arguments) }
        #expect(selections.map { [scene, harness].filter($0.selects) } == shards.map { shard in [scene, harness].filter { shard.suites.contains($0.suites[0]) } })
        #expect(one.map(\.label) == ["design-harness"])
        #expect(try one.map { try SwiftTestingSelection(words: $0.arguments) }.map { [scene, harness].filter($0.selects) } == [[harness]])
        #expect(cost.map(\.label) == ["cost-design-scene"])
        #expect(cost.first?.arguments.contains("--no-parallel") == true)
    }

    @Test func filteredDesignSplitsTheSameTestsAcrossProcesses() async throws {
        // Arrange
        let filter = #"^FabricDesignTests\."#
        let theme = TestID(
            module: "FabricDesignTests", suites: ["ThemeWindowRenders"],
            function: "twoMadeUpThemesDrawTheWholeWindow()", file: "ThemeWindowRenders.swift")
        let audit = TestID(
            module: "FabricDesignTests", suites: ["RevisionThreeAuditTests"],
            function: "colourAuditFlagsColoursWithoutARoleAndRedOutsideFailure()", file: "RevisionThreeAuditTests.swift")
        let design = SampleTests.design + [theme, audit]

        // Act
        let calls = try await RunnerCalls.printed("design", extra: ["--filter", filter])
        let selections = try calls.map { try SwiftTestingSelection(words: $0.arguments) }

        // Assert
        #expect(calls.count == 8)
        #expect(design.allSatisfy { test in selections.filter { $0.selects(test) }.count == 1 })
        let themeShard = try #require(selections.first { $0.selects(theme) })
        #expect(design.filter(themeShard.selects) == [theme])
        #expect(SampleTests.library.allSatisfy { test in !selections.contains { $0.selects(test) } })
    }

    /// Every suite of FabricDesignTests (each `@Suite` type of the target's Swift files) is in exactly one shard, and every
    /// suite a shard names exists, so a new render suite never runs in no shard or in two (DESIGN.md 5.1, W14.17).
    @Test func everyDesignSuiteIsInExactlyOneShard() throws {
        // Arrange
        let named = try DesignShards.read().flatMap(\.suites)

        // Act
        let declared = try DesignShards.declaredSuites()

        // Assert
        #expect(named.sorted() == declared.sorted())
        #expect(Set(named).count == named.count)
    }

    /// The design target's renders take minutes and run in their own shards (`scripts/design-shards.txt`), so `unit`
    /// (and with it `all`) leaves the whole target to `design` and keeps the library tests.
    @Test func unitSuiteLeavesTheDesignTargetToTheDesignSuite() async throws {
        // Arrange
        let suite = "unit"

        // Act
        let selection = try await RunnerSelection.of(suite)

        // Assert
        #expect((SampleTests.design + SampleTests.library).filter(selection.selects) == SampleTests.library)
    }

    /// GlassScreenCheck captures the probe shell's window on the real screen, the tests' one approved screen capture
    /// (docs/design/owner-decisions.md, "Approved real devices in tests"), so it runs only in `platform --opt-in`: no
    /// call of a default suite (`all`, `cost` and the suites they run, `design`) selects it. The platform suite's own
    /// filter selects the sample, so the sample is shaped like the real check's ID.
    @Test func noDefaultSuiteSelectsTheGlassScreenCheck() async throws {
        // Arrange
        let glass = SampleTests.glassScreenCheck
        let suites = ["unit", "integration", "interop", "calls", "system", "ui", "locale", "design", "all", "cost"]

        // Act
        var selecting: [String] = []
        for suite in suites {
            for call in try await RunnerCalls.printed(suite) where try SwiftTestingSelection(words: call.arguments).selects(glass) {
                selecting.append("\(suite): \(call.label)")
            }
        }

        // Assert
        #expect(try SwiftTestingSelection(words: ["--filter", "FabricPlatformChecks"]).selects(glass))
        #expect(selecting == [])
    }

    /// A filter naming one test narrows `calls` to that test of the calls suites, although the suite's own pattern
    /// matches the calls suite's ID and the caller's matches only the test's.
    @Test func filterAfterSeparatorNarrowsTheCallsSuiteToOneTest() async throws {
        // Arrange
        let candidates = SampleTests.callsSuite + SampleTests.mentioningCalls

        // Act
        let selection = try await RunnerSelection.of("calls", extra: ["--filter", "videoInviteAnswered"])

        // Assert
        #expect(candidates.filter(selection.selects) == [SampleTests.aiortcReceiveOnlyVideo])
    }

    /// The interface bundles run in several test processes each (their tests are nearly all `@MainActor`, so one
    /// process runs them one at a time), and every test of them runs in exactly one process: a test of each file a
    /// process's pattern names, and of a file no pattern names (one added after the split was dealt), is selected by
    /// exactly one call, also when a caller's --filter narrows the suite.
    @Test(arguments: [
        TargetSuite(suite: "ui", module: "FabricUITests"),
        TargetSuite(suite: "ui", module: "FabricAppRoleTests"),
        TargetSuite(suite: "integration", module: "FabricCapabilityTests"),
    ])
    func splitBundleRunsEachTestInExactlyOneProcess(target: TargetSuite) async throws {
        // Arrange
        let whole = try await RunnerSelection.of(target.suite)
        let narrowed = try await RunnerSelection.of(target.suite, extra: ["--filter", "Tests"])
        let printed = try await RunnerCalls.printed(target.suite)
        let arguments = printed.filter { $0.label.hasPrefix("\(target.suite)-\(target.module)-") }.flatMap(\.arguments)
        let lists: [Substring] = arguments.flatMap { argument in
            argument.matches(of: #/\(\?:([^)]*)\)\\\.swift:/#).map { $0.output.1 }
        }
        let named: Set<String> = Set(lists.flatMap { $0.split(separator: "|") }.map { String($0).replacing("\\", with: "") })
        let tests: [TestID] = (named.sorted() + ["AddedAfterTheSplitTests"]).map { stem in
            TestID(module: target.module, suites: [stem], function: "runs()", file: stem + ".swift")
        }

        // Act
        let wholeRuns: [String] = tests.filter { whole.labels(running: $0).count != 1 }.map { $0.description }
        let narrowedRuns: [String] = tests.filter { narrowed.labels(running: $0).count != 1 }.map { $0.description }

        // Assert
        #expect(named.count > 20)
        #expect(Set(whole.calls.filter { $0.bundle == target.module }.map(\.label)).count > 1)
        #expect(wholeRuns == [])
        #expect(narrowedRuns == [])
    }
}

/// A target suite of the runner and the test module it selects.
struct TargetSuite: Sendable, CustomTestStringConvertible {
    /// The runner's suite argument.
    let suite: String
    /// The test module whose tests the suite runs.
    let module: String

    /// The suite argument, so each case is named by the suite it checks.
    var testDescription: String { suite }
}

/// One test function as Swift Testing identifies it, with the IDs its selection is matched against.
struct TestID: Equatable, CustomStringConvertible {
    /// The test target's module.
    let module: String
    /// The enclosing suite types, outermost first.
    let suites: [String]
    /// The function's name with its argument labels, as `func()` or `func(arg:)`.
    let function: String
    /// The source file's name, which Swift Testing puts into the test's ID.
    let file: String

    /// Swift Testing's ID of each enclosing suite (`Module.Outer`, `Module.Outer/Inner`) and of the test itself
    /// (`Module.Outer/Inner/function()/File.swift:line:column`), the strings a `--filter` or `--skip` regex is
    /// matched against (verified with `swift test` on Swift 6.4: a suite's match selects all its tests, a module
    /// name alone is never matched).
    var matchedIDs: [String] {
        let suiteIDs = suites.indices.map { module + "." + suites[...$0].joined(separator: "/") }
        let suitePath = suiteIDs.last ?? module
        return suiteIDs + ["\(suitePath)/\(function)/\(file):20:5"]
    }

    /// The test's own ID, so a failed expectation names the test.
    var description: String { matchedIDs.last ?? module }
}

/// Real tests of this repository, or tests shaped like them, that a selector must place correctly.
enum SampleTests {
    /// W3.1's wake test in FabricIntegrationTests.
    static let wakeLongPoll = TestID(
        module: "FabricIntegrationTests", suites: ["EpochIntegrationTests"],
        function: "wakeCancelsBlackHoledLongPollAndReissuesWithinOneSecond()", file: "EpochIntegrationTests.swift")
    /// W6.1's PLAN-named acceptance test.
    static let deadlineLongPoll = TestID(
        module: "FabricIntegrationTests", suites: ["SyncEngineDeadlineTests"],
        function: "blackHoledLongPollThenInterfaceChangeReissuesWithinTwoSeconds()", file: "SyncEngineDeadlineTests.swift")
    /// W6.1's regression test.
    static let lateLongPoll = TestID(
        module: "FabricIntegrationTests", suites: ["SyncEngineYieldTests"],
        function: "yieldBeforeFirstByteIgnoresPreviousEngineLongPollArrivingLate()", file: "SyncEngineYieldTests.swift")
    /// An integration test that mentions nothing long.
    static let integrationPlain = TestID(
        module: "FabricIntegrationTests", suites: ["SyncEngineYieldTests"],
        function: "yieldBeforeFirstByteCancelsAtOnce()", file: "SyncEngineYieldTests.swift")
    /// An integration suite whose type name ends in `LongTests`, which the integration suite runs like any other.
    static let integrationLongNamedSuite = TestID(
        module: "FabricIntegrationTests", suites: ["MediaTransferLongTests"],
        function: "encryptedTransferHoldsAtMostFourChunks()", file: "MediaTransferLongTests.swift")

    /// The integration samples, in declaration order.
    static let integration = [wakeLongPoll, deadlineLongPoll, lateLongPoll, integrationLongNamedSuite, integrationPlain]

    /// Library tests whose names mention `Calls`, which belong to `unit`: a process log test and a call state test.
    static let mentioningCalls = [
        TestID(
            module: "FabricSyncTests", suites: ["ProcessLogTests"],
            function: "twoLogCallsOfTheSameTextCountTwice()", file: "ProcessLogTests.swift"),
        TestID(
            module: "FabricVoIPTests", suites: ["CallStateTests"],
            function: "twoHangupCallsEndTheCallOnce()", file: "CallStateTests.swift"),
    ]

    /// W12.1's C74 and C83 regression test of the app role, whose name mentions `Calls`, which `ui` runs.
    static let appRoleLaunchPath = TestID(
        module: "FabricAppRoleTests", suites: ["LaunchPathTests"],
        function: "firstFrameMakesZeroRequestsAndZeroDecryptCalls()", file: "LaunchPathTests.swift")
    /// A settings pane test of the app role, whose name mentions `Calls`, which `ui` runs.
    static let appRoleSettingsPane = TestID(
        module: "FabricAppRoleTests", suites: ["SettingsCompositionTests"],
        function: "callsPanePinsTheNextCallsCameraAndOpensThePrivacyPanes()", file: "SettingsCompositionTests.swift")

    /// The app role samples, which only `ui` runs.
    static let appRole = [appRoleLaunchPath, appRoleSettingsPane]

    /// A test of FabricUITests that mentions nothing another suite selects.
    static let uiPlain = TestID(
        module: "FabricUITests", suites: ["TimelineListTests"], function: "appendedRowIsShownLast()", file: "TimelineListTests.swift")

    /// PN's ring test in FabricSystemTests, which `system` runs and `calls` must not run again.
    static let systemMentioningCalls = TestID(
        module: "FabricSystemTests", suites: ["CallSystemTests"],
        function: "endedOrExpiredCallsNeverRing(call:)", file: "CallSystemTests.swift")

    /// The calls suite's two-way video test against aiortc.
    static let aiortcTwoWayVideo = TestID(
        module: "FabricCallMediaTests", suites: ["AiortcMediaCallsTests"],
        function: "aiortcPeerExchangesVideoBothWaysAndSendsAudio()", file: "AiortcMediaCallsTests.swift")
    /// The calls suite's answer-without-camera test against aiortc.
    static let aiortcReceiveOnlyVideo = TestID(
        module: "FabricCallMediaTests", suites: ["AiortcMediaCallsTests"],
        function: "videoInviteAnsweredWithoutCameraHasRecvOnlyVideo()", file: "AiortcMediaCallsTests.swift")

    /// Tests of the calls suite against aiortc, which only `calls` runs.
    static let callsSuite = [aiortcTwoWayVideo, aiortcReceiveOnlyVideo]

    /// W14.2's render test in FabricDesignTests, which only `design` runs.
    static let designRender = TestID(
        module: "FabricDesignTests", suites: ["DesignSceneTests"],
        function: "renderOfTodaysWindowIsNotBlank()", file: "DesignSceneTests.swift")
    /// The design audits' writing test in FabricDesignTests, which only `design` runs.
    static let designAudits = TestID(
        module: "FabricDesignTests", suites: ["DesignAuditsWriteTests"],
        function: "designAuditsWriteEveryAuditsFindings()", file: "DesignAuditsWriteTests.swift")

    /// The design samples.
    static let design = [designRender, designAudits]

    /// GlassScreenCheck's light half on the probe shell, which only `platform --opt-in` runs: it captures the screen.
    static let glassScreenCheck = TestID(
        module: "FabricPlatformChecks", suites: ["PlatformChecks", "GlassShell"],
        function: "glassItemsInLightAtTheCurrentGlass()", file: "GlassShellChecks.swift")

    /// Library tests whose names mention `Long`, which belong to `unit`.
    static let library = [
        TestID(
            module: "FabricSyncTests", suites: ["SyncEngineLoopTests"],
            function: "immediateEmptyLongPollsBackOffFromTheThird()", file: "SyncEngineLoopTests.swift"),
        TestID(
            module: "FabricNotifyTests", suites: ["ArrivalClassifierTests"],
            function: "onlyLongOrUnobservedWindowsOpenEpisodes()", file: "ArrivalClassifierTests.swift"),
    ]
}

/// `swift test`'s test selection rebuilt from its arguments: a test runs when no `--filter` is given or one matches an
/// ID of the test or of a suite around it, and no `--skip` matches any of them. Like Swift Testing, each argument is an
/// unanchored, case-sensitive Swift regex.
struct SwiftTestingSelection {
    /// The `--filter` patterns.
    let filters: [Regex<AnyRegexOutput>]
    /// The `--skip` patterns.
    let skips: [Regex<AnyRegexOutput>]

    /// Reads the patterns of one `swift test` call, given as its space-separated words.
    init(words: [String]) throws {
        let pairs = zip(words, words.dropFirst())
        filters = try pairs.filter { $0.0 == "--filter" }.map { try Regex($0.1) }
        skips = try pairs.filter { $0.0 == "--skip" }.map { try Regex($0.1) }
    }

    /// Whether `swift test` runs `test`.
    func selects(_ test: TestID) -> Bool {
        let ids = test.matchedIDs
        let matches = { (pattern: Regex<AnyRegexOutput>) in ids.contains { $0.contains(pattern) } }
        return (filters.isEmpty || filters.contains(where: matches)) && !skips.contains(where: matches)
    }
}

/// What a suite of `scripts/test.sh` runs, read from `--print-calls`: one bash, no throwaway repository, nothing written
/// or started (RunnerTemporaryFolderTests ties the printed calls to the ones a run makes). A suite whose test processes
/// the runner launches itself prints one call per process, labelled with the bundle it runs when it has several
/// (`ui-FabricUITests-3`); such a call runs only the tests of that bundle.
enum RunnerSelection {
    /// The tests `suite` runs, with `extra` after `--` when given.
    static func of(_ suite: String, extra: [String] = []) async throws -> SuiteSelection {
        try SuiteSelection(calls: try await RunnerCalls.printed(suite, extra: extra))
    }
}

/// The union of a suite's printed calls, each limited to the bundle its label names.
struct SuiteSelection {
    /// One printed call: the bundle its label names (none for a call that may run any bundle), and its selection.
    struct Call {
        /// The call's label.
        let label: String
        /// The test target whose bundle the call runs, when its label names one.
        let bundle: String?
        /// Its `--filter` and `--skip` patterns.
        let selection: SwiftTestingSelection
    }

    /// Every call of the suite.
    let calls: [Call]

    /// Reads printed calls.
    init(calls printed: [RunnerCalls]) throws {
        calls = try printed.map { call in
            let bundle = call.label.split(separator: "-").first { $0.wholeMatch(of: #/Fabric[A-Za-z]+Tests/#) != nil }
            return Call(label: call.label, bundle: bundle.map(String.init), selection: try SwiftTestingSelection(words: call.arguments))
        }
    }

    /// The labels of the calls that run `test`.
    func labels(running test: TestID) -> [String] {
        calls.filter { ($0.bundle == nil || $0.bundle == test.module) && $0.selection.selects(test) }.map(\.label)
    }

    /// Whether the suite runs `test`.
    func selects(_ test: TestID) -> Bool {
        !labels(running: test).isEmpty
    }
}

/// The `swift test` calls `scripts/test.sh --print-calls` prints.
struct RunnerCalls {
    /// The call's label (`unit`, `locale-tr_TR`, `cost-unit`).
    let label: String
    /// Its selection arguments, as the runner passes them.
    let arguments: [String]

    /// The runner's default way of running suites (each suite's test processes launched by the runner), whatever the
    /// environment of the process running these tests says.
    static let defaultEnvironment = ["FABRIC_UNIT_BUNDLE_WIDTH": "4"]

    /// The calls of `suite` with `extra` after `--`, run through the repository's own runner (`runner`, when given,
    /// is another copy of it) in `environment`.
    static func printed(
        _ suite: String, options: [String] = [], extra: [String] = [], runner: URL = Tooling.script("test.sh"),
        environment: [String: String] = defaultEnvironment
    ) async throws -> [RunnerCalls] {
        let arguments = [suite] + options + ["--print-calls"] + (extra.isEmpty ? [] : ["--"] + extra)
        let result = try await Tooling.run(runner, arguments: arguments, environment: environment)
        guard result.status == 0 else {
            throw ToolingError.runnerCallsUnexpected("--print-calls failed: \(result.standardError)")
        }
        return result.standardOutput.split(separator: "\n").map { line in
            let words = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            return RunnerCalls(label: words.first ?? "", arguments: Array(words.dropFirst()))
        }
    }
}

/// The design suite's shards as scripts/design-shards.txt lists them, and the suites FabricDesignTests declares.
enum DesignShards {
    /// One shard: its name and the suites it runs.
    struct Shard {
        /// The shard's name (`design-<name>` labels its call).
        let name: String
        /// The suite type names it runs.
        let suites: [String]
    }

    /// The shards, in the file's order.
    static func read() throws -> [Shard] {
        let text = try String(contentsOf: Tooling.script("design-shards.txt"), encoding: .utf8)
        return text.split(separator: "\n").filter { !$0.hasPrefix("#") && !$0.isEmpty }.map { line in
            let words = line.split(separator: " ")
            return Shard(name: String(words[0]), suites: words.dropFirst().first.map { $0.split(separator: ",").map(String.init) } ?? [])
        }
    }

    /// The name of every type the target's Swift files declare right after an `@Suite` attribute.
    static func declaredSuites() throws -> [String] {
        let folder = Tooling.repositoryRoot.appending(path: "Tests/FabricDesignTests", directoryHint: .isDirectory)
        let files = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil)?.compactMap { $0 as? URL } ?? []
        let suite = #/@Suite(?:\([^\n]*\))?\s*\n(?:@[A-Za-z]+\s*\n)*\s*(?:final\s+)?(?:struct|class|enum|actor)\s+([A-Za-z0-9_]+)/#
        return try files.filter { $0.pathExtension == "swift" }.flatMap { file in
            try String(contentsOf: file, encoding: .utf8).matches(of: suite).map { String($0.output.1) }
        }
    }
}
