import FabricTestScratchTesting
import Foundation
import Testing

/// The tests a name-selected suite of `scripts/test.sh` actually runs: the runner's `--filter` and `--skip` arguments,
/// taken from the stand-in `swift` log, are evaluated the way Swift Testing evaluates them (``SwiftTestingSelection``)
/// over IDs of real tests of this repository, so a selector that catches more than its convention is caught here
/// rather than by a suite that silently never runs a test.
@Suite(.scratchDirectory)
struct RunnerSuiteSelectionTests {
    /// W6.1's acceptance test, its regression test and W3.1's wake test hold `LongPoll` in their names; the integration
    /// suite must run them and leave only the long suites (`...LongTests`) out.
    @Test func integrationSuiteRunsLongPollTestsAndLeavesOnlyLongSuitesOut() throws {
        // Arrange
        let repository = try RunnerStandIns.make()
        defer { try? FileManager.default.removeItem(at: repository.scratch) }

        // Act
        let selection = try repository.selection(of: "integration")

        // Assert
        #expect(SampleTests.integration.filter(selection.selects) == [
            SampleTests.wakeLongPoll, SampleTests.deadlineLongPoll, SampleTests.lateLongPoll, SampleTests.integrationPlain,
        ])
    }

    /// The other target suites that leave the long suites out keep their own tests whose names or files mention
    /// `Long`, and drop a long suite of their target with every test in it.
    @Test(arguments: [
        TargetSuite(suite: "interop", module: "FabricInteropTests"),
        TargetSuite(suite: "system", module: "FabricSystemTests"),
    ])
    func targetSuiteKeepsTestsMentioningLongAndDropsItsLongSuites(target: TargetSuite) throws {
        // Arrange
        let repository = try RunnerStandIns.make()
        defer { try? FileManager.default.removeItem(at: repository.scratch) }
        let kept = TestID(module: target.module, suites: ["HandoverTests"], function: "staleLongPollIsDropped()", file: "LongPollTests.swift")
        let dropped = TestID(module: target.module, suites: ["AgentSoakLongTests"], function: "agentStaysWithinBounds()", file: "AgentSoak.swift")

        // Act
        let selection = try repository.selection(of: target.suite)

        // Assert
        #expect([kept, dropped].filter(selection.selects) == [kept])
    }

    /// A Budget suite asserts a release wall-clock budget that a debug build cannot meet (W8.1's
    /// `ReconcilerBudgetTests` took about 28 ms at p95 against 6 ms when `integration` ran it), so every target suite
    /// leaves its target's Budget suites to `bench` and keeps the target's other tests.
    @Test(arguments: [
        TargetSuite(suite: "integration", module: "FabricIntegrationTests"),
        TargetSuite(suite: "interop", module: "FabricInteropTests"),
        TargetSuite(suite: "system", module: "FabricSystemTests"),
        TargetSuite(suite: "ui", module: "FabricUITests"),
    ])
    func targetSuiteLeavesItsWallClockSuitesToBench(target: TargetSuite) throws {
        // Arrange
        let repository = try RunnerStandIns.make()
        defer { try? FileManager.default.removeItem(at: repository.scratch) }
        let kept = TestID(
            module: target.module, suites: ["ReconcilerOrderTests"],
            function: "addsPendingRowsRingFirst()", file: "ReconcilerOrderTests.swift")
        let dropped = TestID(
            module: target.module, suites: ["ReconcilerBudgetTests"],
            function: "reconcilerPassWithTwentyAddsStaysWithinSixMilliseconds()", file: "ReconcilerBudgetTests.swift")

        // Act
        let selection = try repository.selection(of: target.suite)

        // Assert
        #expect([kept, dropped].filter(selection.selects) == [kept])
    }

    /// `unit` keeps library tests whose names mention `Long` and leaves the long suites to `long`.
    @Test func unitSuiteKeepsLibraryTestsMentioningLong() throws {
        // Arrange
        let repository = try RunnerStandIns.make()
        defer { try? FileManager.default.removeItem(at: repository.scratch) }
        let longSuite = TestID(module: "FabricSyncTests", suites: ["CatchUpLongTests"], function: "millionEventsStayBounded()", file: "CatchUp.swift")

        // Act
        let selection = try repository.selection(of: "unit")

        // Assert
        #expect((SampleTests.library + [longSuite]).filter(selection.selects) == SampleTests.library)
    }

    /// A `--filter` after `--` narrows the integration suite to the integration tests it matches: `swift test` ORs
    /// its filters, so passing the pattern on beside the suite's own ran the whole suite plus every other module's
    /// tests the pattern matched. A Budget or long suite the pattern matches stays out, as in the whole suite.
    @Test(arguments: [["--filter", "SyncEngineYieldTests"], ["--filter=SyncEngineYieldTests"]])
    func filterAfterSeparatorNarrowsTheIntegrationSuite(extra: [String]) throws {
        // Arrange
        let repository = try RunnerStandIns.make()
        defer { try? FileManager.default.removeItem(at: repository.scratch) }
        let otherModule = TestID(
            module: "FabricSyncTests", suites: ["SyncEngineYieldTests"], function: "yieldsAtOnce()", file: "SyncEngineYieldTests.swift")
        let budget = TestID(
            module: "FabricIntegrationTests", suites: ["SyncEngineYieldBudgetTests"],
            function: "yieldWithinTenMilliseconds()", file: "SyncEngineYieldBudgetTests.swift")
        let long = TestID(
            module: "FabricIntegrationTests", suites: ["SyncEngineYieldLongTests"],
            function: "yieldsAMillionTimes()", file: "SyncEngineYieldLongTests.swift")

        // Act
        let selection = try repository.selection(of: "integration", extra: extra)

        // Assert
        #expect((SampleTests.integration + [otherModule, budget, long]).filter(selection.selects) == [
            SampleTests.lateLongPoll, SampleTests.integrationPlain,
        ])
    }

    /// A filter naming one test narrows `long` to that test of the long suites, although the suite's own pattern
    /// matches the long suite's ID and the caller's matches only the test's.
    @Test func filterAfterSeparatorNarrowsTheLongSuiteToOneTest() throws {
        // Arrange
        let repository = try RunnerStandIns.make()
        defer { try? FileManager.default.removeItem(at: repository.scratch) }
        let sibling = TestID(
            module: "FabricIntegrationTests", suites: ["MediaTransferLongTests"],
            function: "plainFourGigabyteFileRoundTripsLong()", file: "MediaTransferLongTests.swift")
        let namesake = TestID(
            module: "FabricIntegrationTests", suites: ["MediaTransferTests"],
            function: "encryptedFourGigabyteFileRoundTripsWithinFootprintLong()", file: "MediaTransferTests.swift")

        // Act
        let selection = try repository.calls(of: "long", extra: ["--filter", "encryptedFourGigabyte"])

        // Assert
        #expect([SampleTests.transferLong, sibling, namesake].filter(selection.selects) == [SampleTests.transferLong])
    }

    /// W0.5's template-start timing is a wall-clock budget, so `integration` runs only the functional template test
    /// and leaves the timing to `bench`, whose Budget run a filter narrows to that one suite.
    @Test func templateStartTimingRunsWithBenchAndItsFunctionalTestWithIntegration() throws {
        // Arrange
        let repository = try RunnerStandIns.make()
        let benchRepository = try RunnerStandIns.make()
        defer {
            try? FileManager.default.removeItem(at: repository.scratch)
            try? FileManager.default.removeItem(at: benchRepository.scratch)
        }
        let otherBudget = TestID(
            module: "FabricIntegrationTests", suites: ["SendEchoBudgetTests"],
            function: "echoWithin100msDuring300RoomCatchUp()", file: "SendEchoBudgetTests.swift")
        let candidates = [SampleTests.templateStartFunctional, SampleTests.templateStartTiming, otherBudget]

        // Act
        let integration = try repository.selection(of: "integration")
        let bench = try benchRepository.selection(of: "bench", extra: ["--filter", "Tuwunel"])

        // Assert
        #expect(candidates.filter(integration.selects) == [SampleTests.templateStartFunctional])
        #expect(candidates.filter(bench.selects) == [SampleTests.templateStartTiming])
    }

    /// `long` runs every test of a long suite, nested ones included, and nothing whose name or file merely mentions
    /// `Long`.
    @Test func longSuiteRunsExactlyTheLongSuites() throws {
        // Arrange
        let repository = try RunnerStandIns.make()
        defer { try? FileManager.default.removeItem(at: repository.scratch) }
        let nested = TestID(module: "FabricJSONTests", suites: ["FabricJSONSuite", "ParserLongTests"], function: "parsesHugeDocument()", file: "Parser.swift")
        let candidates = SampleTests.integration + SampleTests.library + [nested]

        // Act
        let selection = try repository.calls(of: "long")

        // Assert
        #expect(candidates.filter(selection.selects) == [SampleTests.transferLong, nested])
    }

    /// ES-B15's transfer is measured in the system allocator's space-efficient mode, which the allocator reads when a
    /// process starts, so `long` runs it in a `swift test` call of its own launched with `MallocSpaceEfficient=1`, and
    /// every other long suite in a call without the variable: a host another long suite starts (PN-S28c's app host)
    /// inherits the call's environment and has to keep the mode it ships in.
    @Test func longSuiteRunsTheTransferAloneInTheSpaceEfficientMode() throws {
        // Arrange
        let repository = try RunnerStandIns.make()
        defer { try? FileManager.default.removeItem(at: repository.scratch) }
        let others = [
            TestID(
                module: "FabricIntegrationTests", suites: ["KeyImportFootprintLongTests"],
                function: "importOf300MBStaysUnderMemoryCeiling()", file: "KeyImportFootprintLongTests.swift"),
            TestID(
                module: "FabricSystemTests", suites: ["HostSoakLongTests"],
                function: "appAndAgentStayWithinTheirBounds()", file: "HostSoakSystemTests.swift"),
        ]
        let candidates = [SampleTests.transferLong] + others

        // Act
        let selection = try repository.calls(of: "long")

        // Assert
        let modes = selection.calls.map(\.spaceEfficient)
        #expect(modes.sorted { ($0 ?? "") < ($1 ?? "") } == [nil, "1"])
        let efficient = selection.calls.filter { $0.spaceEfficient == "1" }.map { candidates.filter($0.selection.selects) }
        let standard = selection.calls.filter { $0.spaceEfficient == nil }.map { candidates.filter($0.selection.selects) }
        #expect(efficient == [[SampleTests.transferLong]])
        #expect(standard == [others])
    }

    /// W12.1's C74 and C83 regression test `firstFrameMakesZeroRequestsAndZeroDecryptCalls` and the other library
    /// tests whose names hold `Calls` belong to `unit`; a bare `Calls` selector left them out of every default suite
    /// but `calls`. `unit` still leaves the calls suites (`...CallsTests`) to `calls`.
    @Test func unitSuiteKeepsLibraryTestsMentioningCallsAndLeavesTheCallsSuites() throws {
        // Arrange
        let repository = try RunnerStandIns.make()
        defer { try? FileManager.default.removeItem(at: repository.scratch) }

        // Act
        let selection = try repository.selection(of: "unit")

        // Assert
        #expect((SampleTests.mentioningCalls + SampleTests.callsSuite).filter(selection.selects) == SampleTests.mentioningCalls)
    }

    /// `calls` runs every test of a calls suite, nested ones included, and nothing whose name or file merely mentions
    /// `Calls`: not the library tests `unit` runs and not the system test `system` runs.
    @Test func callsSuiteRunsExactlyTheCallsSuites() throws {
        // Arrange
        let repository = try RunnerStandIns.make()
        defer { try? FileManager.default.removeItem(at: repository.scratch) }
        let nested = TestID(
            module: "FabricCallMediaTests", suites: ["CallMediaSuite", "GlareCallsTests"],
            function: "glareConverges()", file: "Glare.swift")
        let candidates = SampleTests.mentioningCalls + [SampleTests.systemMentioningCalls] + SampleTests.callsSuite + [nested]

        // Act
        let selection = try repository.selection(of: "calls")

        // Assert
        #expect(candidates.filter(selection.selects) == SampleTests.callsSuite + [nested])
    }

    /// `system` and `interop` keep their own tests whose names mention `Calls`, and `interop` drops a calls suite of
    /// its target with every test in it.
    @Test(arguments: [
        TargetSuite(suite: "interop", module: "FabricInteropTests"),
        TargetSuite(suite: "system", module: "FabricSystemTests"),
    ])
    func targetSuiteKeepsTestsMentioningCalls(target: TargetSuite) throws {
        // Arrange
        let repository = try RunnerStandIns.make()
        defer { try? FileManager.default.removeItem(at: repository.scratch) }
        let kept = TestID(
            module: target.module, suites: ["CallSystemTests"],
            function: "endedOrExpiredCallsNeverRing(call:)", file: "CallSystemTests.swift")
        let callsSuite = TestID(
            module: target.module, suites: ["NioCallsTests"], function: "nioAnswersAnInvite()", file: "NioCallsTests.swift")
        let expected = target.suite == "interop" ? [kept] : [kept, callsSuite]

        // Act
        let selection = try repository.selection(of: target.suite)

        // Assert
        #expect([kept, callsSuite].filter(selection.selects) == expected)
    }

    /// The design suite (DESIGN.md 4.4, CR-W14-14) runs the tests of the design target and leaves its Budget suites to
    /// `bench`; no test of another target runs in it.
    @Test func designSuiteRunsTheDesignTargetAndLeavesItsWallClockSuitesToBench() throws {
        // Arrange
        let repository = try RunnerStandIns.make()
        defer { try? FileManager.default.removeItem(at: repository.scratch) }
        let candidates = SampleTests.design + [SampleTests.integrationPlain] + SampleTests.library

        // Act
        let selection = try repository.selection(of: "design")

        // Assert
        #expect(candidates.filter(selection.selects) == [SampleTests.designRender])
    }

    /// The design target's renders take minutes and need tuwunel, so `unit` (and with it `all`) leaves the whole
    /// target to `design` and keeps the library tests.
    @Test func unitSuiteLeavesTheDesignTargetToTheDesignSuite() throws {
        // Arrange
        let repository = try RunnerStandIns.make()
        defer { try? FileManager.default.removeItem(at: repository.scratch) }

        // Act
        let selection = try repository.selection(of: "unit")

        // Assert
        #expect((SampleTests.design + SampleTests.library).filter(selection.selects) == SampleTests.library)
    }

    /// A filter naming one test narrows `calls` to that test of the calls suites, although the suite's own pattern
    /// matches the calls suite's ID and the caller's matches only the test's.
    @Test func filterAfterSeparatorNarrowsTheCallsSuiteToOneTest() throws {
        // Arrange
        let repository = try RunnerStandIns.make()
        defer { try? FileManager.default.removeItem(at: repository.scratch) }
        let candidates = SampleTests.callsSuite + SampleTests.mentioningCalls

        // Act
        let selection = try repository.selection(of: "calls", extra: ["--filter", "videoInviteAnswered"])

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
    /// ES-B15, the long suite's 4 GB transfer.
    static let transferLong = TestID(
        module: "FabricIntegrationTests", suites: ["MediaTransferLongTests"],
        function: "encryptedFourGigabyteFileRoundTripsWithinFootprintLong()", file: "MediaTransferLongTests.swift")

    /// W0.5's functional template test in the integration suite.
    static let templateStartFunctional = TestID(
        module: "FabricIntegrationTests", suites: ["TuwunelInstanceTests"],
        function: "instanceClonedFromTheTemplateAnswersVersions()", file: "TuwunelInstanceTests.swift")
    /// W0.5's PLAN-named template-start budget, which only `bench` runs.
    static let templateStartTiming = TestID(
        module: "FabricIntegrationTests", suites: ["TuwunelTemplateStartBudgetTests"],
        function: "tuwunelStartsFromTemplateUnderOneSecond()", file: "TuwunelTemplateStartBudgetTests.swift")

    /// The integration samples, in declaration order.
    static let integration = [wakeLongPoll, deadlineLongPoll, lateLongPoll, transferLong, integrationPlain]

    /// Library tests whose names mention `Calls`, which belong to `unit`: W12.1's C74 and C83 regression test, a
    /// process log test and a settings pane test.
    static let mentioningCalls = [
        TestID(
            module: "FabricAppRoleTests", suites: ["LaunchPathTests"],
            function: "firstFrameMakesZeroRequestsAndZeroDecryptCalls()", file: "LaunchPathTests.swift"),
        TestID(
            module: "FabricSyncTests", suites: ["ProcessLogTests"],
            function: "twoLogCallsOfTheSameTextCountTwice()", file: "ProcessLogTests.swift"),
        TestID(
            module: "FabricAppRoleTests", suites: ["SettingsCompositionTests"],
            function: "callsPanePinsTheNextCallsCameraAndOpensThePrivacyPanes()", file: "SettingsCompositionTests.swift"),
    ]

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

/// One `swift test` call of a runner run: what it selects and the `MallocSpaceEfficient` it was launched with.
struct RunnerTestCall {
    /// The tests the call runs.
    let selection: SwiftTestingSelection
    /// The call's `MallocSpaceEfficient`; `nil` when the variable was unset.
    let spaceEfficient: String?
}

/// Every `swift test` call of one runner run; a test runs when any of them selects it.
struct RunnerSelection {
    /// The calls, in the order the runner made them.
    let calls: [RunnerTestCall]

    /// Whether any call runs `test`.
    func selects(_ test: TestID) -> Bool {
        calls.contains { $0.selection.selects(test) }
    }
}

extension RunnerStandIns {
    /// Runs `suite` through the runner, with `extra` after `--` when given, and returns the selection of the one
    /// `swift test` call it made.
    func selection(of suite: String, extra: [String] = []) throws -> SwiftTestingSelection {
        let calls = try calls(of: suite, extra: extra).calls
        guard calls.count == 1, let call = calls.first else {
            throw ToolingError.runnerCallsUnexpected("expected one swift test call, got \(calls.count)")
        }
        return call.selection
    }

    /// Runs `suite` through the runner, with `extra` after `--` when given, and returns every `swift test` call it
    /// made, read from `allocatorLog`.
    func calls(of suite: String, extra: [String] = []) throws -> RunnerSelection {
        let arguments = extra.isEmpty ? [suite] : [suite, "--"] + extra
        let result = try Tooling.run(runner, arguments: arguments, environment: environment)
        guard result.status == 0 else { throw ToolingError.runnerCallsUnexpected("runner failed: \(result.standardError)") }
        let calls = try lines(of: allocatorLog).compactMap { line -> RunnerTestCall? in
            let fields = line.split(separator: "\t", maxSplits: 1).map(String.init)
            guard fields.count == 2, fields[1].hasPrefix("test ") else { return nil }
            return RunnerTestCall(
                selection: try SwiftTestingSelection(words: fields[1].split(separator: " ").map(String.init)),
                spaceEfficient: fields[0] == "unset" ? nil : fields[0])
        }
        return RunnerSelection(calls: calls)
    }
}
