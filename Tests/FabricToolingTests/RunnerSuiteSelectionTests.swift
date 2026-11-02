import FabricTestScratchTesting
import Foundation
import Testing

/// The tests a name-selected suite of `scripts/test.sh` actually runs: the runner's `--filter` and `--skip` arguments,
/// taken from the stand-in `swift` log, are evaluated the way Swift Testing evaluates them (``SwiftTestingSelection``)
/// over IDs of real tests of this repository, so a selector that catches more than its convention is caught here
/// rather than by a suite that silently never runs a test.
@Suite(.scratchDirectory)
struct RunnerSuiteSelectionTests {
    /// W6.1's acceptance test, its regression test and W3.1's wake test hold `LongPoll` in their names, and a suite
    /// whose type name ends in `LongTests` is an ordinary integration suite now that no `long` suite exists: the
    /// integration suite runs every one of them, so no test falls between two suites.
    @Test func integrationSuiteRunsEveryIntegrationTestMentioningLong() async throws {
        // Arrange
        let repository = try await RunnerStandIns.make()
        defer { try? FileManager.default.removeItem(at: repository.scratch) }

        // Act
        let selection = try await repository.selection(of: "integration")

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
        let repository = try await RunnerStandIns.make()
        defer { try? FileManager.default.removeItem(at: repository.scratch) }
        let candidates = [
            TestID(module: target.module, suites: ["HandoverTests"], function: "staleLongPollIsDropped()", file: "LongPollTests.swift"),
            TestID(module: target.module, suites: ["AgentCensusLongTests"], function: "agentHoldsTenTimers()", file: "AgentCensus.swift"),
        ]

        // Act
        let selection = try await repository.selection(of: target.suite)

        // Assert
        #expect(candidates.filter(selection.selects) == candidates)
    }

    /// A Budget suite asserts a release wall-clock budget that a debug build cannot meet (W8.1's
    /// `ReconcilerBudgetTests` took about 28 ms at p95 against 6 ms when `integration` ran it), so every target suite
    /// leaves its target's Budget suites to `bench` and keeps the target's other tests.
    @Test(arguments: [
        TargetSuite(suite: "integration", module: "FabricIntegrationTests"),
        TargetSuite(suite: "interop", module: "FabricInteropTests"),
        TargetSuite(suite: "system", module: "FabricSystemTests"),
        TargetSuite(suite: "ui", module: "FabricUITests"),
        TargetSuite(suite: "ui", module: "FabricAppRoleTests"),
    ])
    func targetSuiteLeavesItsWallClockSuitesToBench(target: TargetSuite) async throws {
        // Arrange
        let repository = try await RunnerStandIns.make()
        defer { try? FileManager.default.removeItem(at: repository.scratch) }
        let kept = TestID(
            module: target.module, suites: ["ReconcilerOrderTests"],
            function: "addsPendingRowsRingFirst()", file: "ReconcilerOrderTests.swift")
        let dropped = TestID(
            module: target.module, suites: ["ReconcilerBudgetTests"],
            function: "reconcilerPassWithTwentyAddsStaysWithinSixMilliseconds()", file: "ReconcilerBudgetTests.swift")

        // Act
        let selection = try await repository.selection(of: target.suite)

        // Assert
        #expect([kept, dropped].filter(selection.selects) == [kept])
    }

    /// `unit` keeps every library test whose name, file or suite mentions `Long`: with no `long` suite to take
    /// them, a library suite whose type name ends in `LongTests` is the library's own.
    @Test func unitSuiteKeepsEveryLibraryTestMentioningLong() async throws {
        // Arrange
        let repository = try await RunnerStandIns.make()
        defer { try? FileManager.default.removeItem(at: repository.scratch) }
        let longNamedSuite = TestID(
            module: "FabricSyncTests", suites: ["CatchUpLongTests"], function: "millionEventsReadTenPages()", file: "CatchUp.swift")
        let candidates = SampleTests.library + [longNamedSuite]

        // Act
        let selection = try await repository.selection(of: "unit")

        // Assert
        #expect(candidates.filter(selection.selects) == candidates)
    }

    /// The `long` suite is gone (docs/TESTING.md: no test runs alone or for hours), so asking for it is refused like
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
        let repository = try await RunnerStandIns.make()
        defer { try? FileManager.default.removeItem(at: repository.scratch) }
        let interface = [SampleTests.uiPlain] + SampleTests.appRole
        let others = SampleTests.library + SampleTests.mentioningCalls + [SampleTests.integrationPlain, SampleTests.designRender]
        let candidates = interface + others

        // Act
        let selection = try await repository.selection(of: "ui")

        // Assert
        #expect(candidates.filter(selection.selects) == interface)
    }

    /// `unit` leaves the app role's tests to `ui`, so none of them runs twice in `all`, and keeps the library tests.
    @Test func unitSuiteLeavesTheAppRoleTargetToTheUISuite() async throws {
        // Arrange
        let repository = try await RunnerStandIns.make()
        defer { try? FileManager.default.removeItem(at: repository.scratch) }

        // Act
        let selection = try await repository.selection(of: "unit")

        // Assert
        #expect((SampleTests.appRole + SampleTests.library).filter(selection.selects) == SampleTests.library)
    }

    /// A filter after `--` narrows `ui` across both of its targets: a test of either target that the filter matches
    /// runs, and a library test of the same name does not.
    @Test func filterAfterSeparatorNarrowsTheUISuiteAcrossBothTargets() async throws {
        // Arrange
        let repository = try await RunnerStandIns.make()
        defer { try? FileManager.default.removeItem(at: repository.scratch) }
        let uiNamesake = TestID(
            module: "FabricUITests", suites: ["SettingsCompositionTests"], function: "generalPaneShowsTheAccount()",
            file: "SettingsCompositionTests.swift")
        let libraryNamesake = TestID(
            module: "FabricPresentationTests", suites: ["SettingsCompositionTests"], function: "panesAreOrdered()",
            file: "SettingsCompositionTests.swift")
        let candidates = SampleTests.appRole + [SampleTests.uiPlain, uiNamesake, libraryNamesake]

        // Act
        let selection = try await repository.selection(of: "ui", extra: ["--filter", "SettingsComposition"])

        // Assert
        #expect(candidates.filter(selection.selects) == [SampleTests.appRoleSettingsPane, uiNamesake])
    }

    /// A `--filter` after `--` narrows the integration suite to the integration tests it matches: `swift test` ORs
    /// its filters, so passing the pattern on beside the suite's own ran the whole suite plus every other module's
    /// tests the pattern matched. A Budget suite the pattern matches stays out, as in the whole suite.
    @Test(arguments: [["--filter", "SyncEngineYieldTests"], ["--filter=SyncEngineYieldTests"]])
    func filterAfterSeparatorNarrowsTheIntegrationSuite(extra: [String]) async throws {
        // Arrange
        let repository = try await RunnerStandIns.make()
        defer { try? FileManager.default.removeItem(at: repository.scratch) }
        let otherModule = TestID(
            module: "FabricSyncTests", suites: ["SyncEngineYieldTests"], function: "yieldsAtOnce()", file: "SyncEngineYieldTests.swift")
        let budget = TestID(
            module: "FabricIntegrationTests", suites: ["SyncEngineYieldBudgetTests"],
            function: "yieldWithinTenMilliseconds()", file: "SyncEngineYieldBudgetTests.swift")

        // Act
        let selection = try await repository.selection(of: "integration", extra: extra)

        // Assert
        #expect((SampleTests.integration + [otherModule, budget]).filter(selection.selects) == [
            SampleTests.lateLongPoll, SampleTests.integrationPlain,
        ])
    }

    /// W0.5's template-start timing is a wall-clock budget, so `integration` runs only the functional template test
    /// and leaves the timing to `bench`, whose Budget run a filter narrows to that one suite.
    @Test func templateStartTimingRunsWithBenchAndItsFunctionalTestWithIntegration() async throws {
        // Arrange
        let repository = try await RunnerStandIns.make()
        let benchRepository = try await RunnerStandIns.make()
        defer {
            try? FileManager.default.removeItem(at: repository.scratch)
            try? FileManager.default.removeItem(at: benchRepository.scratch)
        }
        let otherBudget = TestID(
            module: "FabricIntegrationTests", suites: ["SendEchoBudgetTests"],
            function: "echoWithin100msDuring300RoomCatchUp()", file: "SendEchoBudgetTests.swift")
        let candidates = [SampleTests.templateStartFunctional, SampleTests.templateStartTiming, otherBudget]

        // Act
        let integration = try await repository.selection(of: "integration")
        let bench = try await benchRepository.selection(of: "bench", extra: ["--filter", "Tuwunel"])

        // Assert
        #expect(candidates.filter(integration.selects) == [SampleTests.templateStartFunctional])
        #expect(candidates.filter(bench.selects) == [SampleTests.templateStartTiming])
    }

    /// W12.1's C74 and C83 regression test `firstFrameMakesZeroRequestsAndZeroDecryptCalls` and the other library
    /// tests whose names hold `Calls` belong to `unit`; a bare `Calls` selector left them out of every default suite
    /// but `calls`. `unit` still leaves the calls suites (`...CallsTests`) to `calls`.
    @Test func unitSuiteKeepsLibraryTestsMentioningCallsAndLeavesTheCallsSuites() async throws {
        // Arrange
        let repository = try await RunnerStandIns.make()
        defer { try? FileManager.default.removeItem(at: repository.scratch) }

        // Act
        let selection = try await repository.selection(of: "unit")

        // Assert
        #expect((SampleTests.mentioningCalls + SampleTests.callsSuite).filter(selection.selects) == SampleTests.mentioningCalls)
    }

    /// `calls` runs every test of a calls suite, nested ones included, and nothing whose name or file merely mentions
    /// `Calls`: not the library tests `unit` runs and not the system test `system` runs.
    @Test func callsSuiteRunsExactlyTheCallsSuites() async throws {
        // Arrange
        let repository = try await RunnerStandIns.make()
        defer { try? FileManager.default.removeItem(at: repository.scratch) }
        let nested = TestID(
            module: "FabricCallMediaTests", suites: ["CallMediaSuite", "GlareCallsTests"],
            function: "glareConverges()", file: "Glare.swift")
        let candidates = SampleTests.mentioningCalls + [SampleTests.systemMentioningCalls] + SampleTests.callsSuite + [nested]

        // Act
        let selection = try await repository.selection(of: "calls")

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
        let repository = try await RunnerStandIns.make()
        defer { try? FileManager.default.removeItem(at: repository.scratch) }
        let kept = TestID(
            module: target.module, suites: ["CallSystemTests"],
            function: "endedOrExpiredCallsNeverRing(call:)", file: "CallSystemTests.swift")
        let callsSuite = TestID(
            module: target.module, suites: ["NioCallsTests"], function: "nioAnswersAnInvite()", file: "NioCallsTests.swift")
        let expected = target.suite == "interop" ? [kept] : [kept, callsSuite]

        // Act
        let selection = try await repository.selection(of: target.suite)

        // Assert
        #expect([kept, callsSuite].filter(selection.selects) == expected)
    }

    /// The design suite (DESIGN.md 4.4, CR-W14-14) runs the tests of the design target and leaves its Budget suites to
    /// `bench`; no test of another target runs in it.
    @Test func designSuiteRunsTheDesignTargetAndLeavesItsWallClockSuitesToBench() async throws {
        // Arrange
        let repository = try await RunnerStandIns.make()
        defer { try? FileManager.default.removeItem(at: repository.scratch) }
        let candidates = SampleTests.design + [SampleTests.integrationPlain] + SampleTests.library

        // Act
        let selection = try await repository.selection(of: "design")

        // Assert
        #expect(candidates.filter(selection.selects) == [SampleTests.designRender])
    }

    /// The design target's renders take minutes and need tuwunel, so `unit` (and with it `all`) leaves the whole
    /// target to `design` and keeps the library tests.
    @Test func unitSuiteLeavesTheDesignTargetToTheDesignSuite() async throws {
        // Arrange
        let repository = try await RunnerStandIns.make()
        defer { try? FileManager.default.removeItem(at: repository.scratch) }

        // Act
        let selection = try await repository.selection(of: "unit")

        // Assert
        #expect((SampleTests.design + SampleTests.library).filter(selection.selects) == SampleTests.library)
    }

    /// A filter naming one test narrows `calls` to that test of the calls suites, although the suite's own pattern
    /// matches the calls suite's ID and the caller's matches only the test's.
    @Test func filterAfterSeparatorNarrowsTheCallsSuiteToOneTest() async throws {
        // Arrange
        let repository = try await RunnerStandIns.make()
        defer { try? FileManager.default.removeItem(at: repository.scratch) }
        let candidates = SampleTests.callsSuite + SampleTests.mentioningCalls

        // Act
        let selection = try await repository.selection(of: "calls", extra: ["--filter", "videoInviteAnswered"])

        // Assert
        #expect(candidates.filter(selection.selects) == [SampleTests.aiortcReceiveOnlyVideo])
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

    /// W0.5's functional template test in the integration suite.
    static let templateStartFunctional = TestID(
        module: "FabricIntegrationTests", suites: ["TuwunelInstanceTests"],
        function: "instanceClonedFromTheTemplateAnswersVersions()", file: "TuwunelInstanceTests.swift")
    /// W0.5's PLAN-named template-start budget, which only `bench` runs.
    static let templateStartTiming = TestID(
        module: "FabricIntegrationTests", suites: ["TuwunelTemplateStartBudgetTests"],
        function: "tuwunelStartsFromTemplateUnderOneSecond()", file: "TuwunelTemplateStartBudgetTests.swift")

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
    /// A wall-clock suite of the design target, which `bench` runs instead of `design`.
    static let designBudget = TestID(
        module: "FabricDesignTests", suites: ["RenderPassBudgetTests"],
        function: "renderPassStaysWithinItsBudget()", file: "RenderPassBudgetTests.swift")

    /// The design samples.
    static let design = [designRender, designBudget]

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

extension RunnerStandIns {
    /// Runs `suite` through the runner, with `extra` after `--` when given, and returns the selection of the one
    /// `swift test` call it made, read from `swiftLog`.
    func selection(of suite: String, extra: [String] = []) async throws -> SwiftTestingSelection {
        let arguments = extra.isEmpty ? [suite] : [suite, "--"] + extra
        let result = try await Tooling.run(runner, arguments: arguments, environment: environment)
        guard result.status == 0 else { throw ToolingError.runnerCallsUnexpected("runner failed: \(result.standardError)") }
        let calls = try lines(of: swiftLog).filter { $0.hasPrefix("test ") }
        guard calls.count == 1, let call = calls.first else {
            throw ToolingError.runnerCallsUnexpected("expected one swift test call, got \(calls.count)")
        }
        return try SwiftTestingSelection(words: call.split(separator: " ").map(String.init))
    }
}
