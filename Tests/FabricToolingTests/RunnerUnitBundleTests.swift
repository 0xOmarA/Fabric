import CryptoKit
import FabricTestScratchTesting
import Foundation
import Testing

/// `scripts/test.sh unit` runs each unit test bundle as its own test process, launched through SwiftPM's
/// `swiftpm-testing-helper` as `swift test` launches it, at most `FABRIC_UNIT_BUNDLE_WIDTH` at a time (run-17
/// E-RUNNER-FINAL), instead of one `swift test` call that runs the bundles one after another. The stand-in build folder
/// holds empty `*.xctest` folders and the stand-in helper records each launch (``RunnerStandIns``).
@Suite(.scratchDirectory)
struct RunnerUnitBundleTests {
    /// Every unit bundle of the build, and none of the targets another suite runs whole, gets one helper call with the
    /// suite's one selection (the printed `unit` call's, a caller's filter ANDed in) and its own stream and xUnit
    /// report; no `swift test` call runs, and the bundles' logs are merged into the suite's log in launch order: the
    /// long bundles first in the runner's order (Search before Runtime), then the others by name.
    @Test func unitLaunchesEveryUnitBundleAsItsOwnTestProcessWithTheSuiteSelection() async throws {
        // Arrange
        let repository = try await RunnerStandIns.make()
        defer { try? FileManager.default.removeItem(at: repository.scratch) }
        let bin = try UnitBundles.make(in: repository, named: UnitBundles.unit + UnitBundles.others)
        let environment = UnitBundles.environment(of: repository, bin: bin, width: 4)
        let printed = try await RunnerCalls.printed("unit", extra: ["--filter", "Alpha"], runner: repository.runner)

        // Act
        let result = try await Tooling.run(
            repository.runner, arguments: ["unit", "--", "--filter", "Alpha"], environment: environment)
        let launches = try repository.lines(of: repository.helperLog).map { $0.components(separatedBy: "\t") }
        let run = try UnitBundles.runFolder(of: repository)

        // Assert
        #expect(result.status == 0, "\(result.standardError)")
        #expect(launches.map(\.[0]).sorted() == UnitBundles.unit.sorted())
        #expect(result.standardError.contains("test.sh: unit: 5 bundles, at most 4 at a time"))
        #expect(try repository.lines(of: repository.swiftLog).filter { $0.hasPrefix("test ") }.isEmpty)
        for launch in launches {
            let executable = "\(bin)/\(launch[0]).xctest/Contents/MacOS/\(launch[0])"
            let words = launch[1].components(separatedBy: " ")
            #expect(Array(words.prefix(2)) == ["--test-bundle-path", executable])
            #expect(Array(words.suffix(3)) == [executable, "--testing-library", "swift-testing"])
            #expect(Array(words.dropFirst(2).prefix { $0 != "--event-stream-output-path" }) == printed.first?.arguments)
            #expect(words.contains("\(run)/events-unit-\(launch[0]).jsonl"))
            #expect(words.contains("\(run)/xunit-unit-\(launch[0]).xml"))
        }
        let merged = try String(contentsOfFile: "\(run)/swift-test-unit.log", encoding: .utf8)
        #expect(merged.components(separatedBy: "\n").filter { $0.hasPrefix("== ") }
            == UnitBundles.launchOrder.map { "== unit-\($0)" })
    }

    /// The testing helper ignores an argument it does not know, so a bundle given `swift test`'s
    /// `--maximum-repetitions` repeated its tests without end: each bundle gets `--repeat-until` and `--skip` as they
    /// are and `--maximum-repetitions` as the helper's `--repetitions`, in either form, and never the `swift test`
    /// spelling.
    @Test(arguments: [
        HelperSpelling(extra: ["--repeat-until", "fail", "--maximum-repetitions", "20"], helper: ["--repeat-until", "fail", "--repetitions", "20"]),
        HelperSpelling(extra: ["--repeat-until=fail", "--maximum-repetitions=3"], helper: ["--repeat-until=fail", "--repetitions", "3"]),
        HelperSpelling(extra: ["--skip", "Slow"], helper: ["--skip", "Slow"]),
    ])
    func eachBundleGetsTheExtraArgumentsInTheHelpersSpelling(spelling: HelperSpelling) async throws {
        // Arrange
        let repository = try await RunnerStandIns.make()
        defer { try? FileManager.default.removeItem(at: repository.scratch) }
        let bin = try UnitBundles.make(in: repository, named: ["RecorderAlphaTests", "RecorderBetaTests"])
        let environment = UnitBundles.environment(of: repository, bin: bin, width: 2)

        // Act
        let result = try await Tooling.run(repository.runner, arguments: ["unit", "--"] + spelling.extra, environment: environment)
        let launches = try repository.lines(of: repository.helperLog).map { $0.components(separatedBy: "\t") }

        // Assert
        #expect(result.status == 0, "\(result.standardError)")
        #expect(launches.count == 2)
        for launch in launches {
            let words = launch[1].components(separatedBy: " ")
            let given = Array(words.prefix { $0 != "--event-stream-output-path" }.suffix(spelling.helper.count))
            #expect(given == spelling.helper)
            #expect(!words.contains { $0.hasPrefix("--maximum-repetitions") })
        }
    }

    /// An extra argument the runner knows no helper spelling for keeps `unit` one `swift test` call, which checks it,
    /// instead of bundles that would ignore it.
    @Test func anExtraArgumentWithoutAHelperSpellingKeepsUnitOneSwiftTestCall() async throws {
        // Arrange
        let repository = try await RunnerStandIns.make()
        defer { try? FileManager.default.removeItem(at: repository.scratch) }
        let bin = try UnitBundles.make(in: repository, named: ["RecorderAlphaTests", "RecorderBetaTests"])
        let environment = UnitBundles.environment(of: repository, bin: bin, width: 2)

        // Act
        let result = try await Tooling.run(
            repository.runner, arguments: ["unit", "--", "--repeat-until", "fail", "--experimental-maximum-parallelization-width", "2"],
            environment: environment)
        let calls = try repository.lines(of: repository.swiftLog).filter { $0.hasPrefix("test ") }

        // Assert
        #expect(result.status == 0, "\(result.standardError)")
        #expect(try repository.lines(of: repository.helperLog).isEmpty)
        #expect(calls.count == 1 && calls.allSatisfy { $0.hasSuffix("--repeat-until fail --experimental-maximum-parallelization-width 2") })
    }

    /// A bundle that the build folder holds for no test target of Package.swift (a removed or renamed target, or a
    /// build of another branch) is never launched, and the run names it; the current targets' bundles still run.
    @Test func unitLeavesOutABundleOfNoCurrentTestTargetAndNamesIt() async throws {
        // Arrange
        let repository = try await RunnerStandIns.make()
        defer { try? FileManager.default.removeItem(at: repository.scratch) }
        let bin = try UnitBundles.make(
            in: repository, named: ["RecorderAlphaTests", "RecorderGoneTests", "FabricIntegrationTests"],
            targets: ["RecorderAlphaTests", "FabricIntegrationTests"])
        let environment = UnitBundles.environment(of: repository, bin: bin, width: 2)

        // Act
        let result = try await Tooling.run(repository.runner, arguments: ["unit"], environment: environment)
        let launched = try repository.lines(of: repository.helperLog).compactMap { $0.components(separatedBy: "\t").first }

        // Assert
        #expect(result.status == 0, "\(result.standardError)")
        #expect(launched == ["RecorderAlphaTests"])
        #expect(result.standardError.contains(
            "test.sh: NOTICE unit leaves out bundles of no test target of Package.swift: RecorderGoneTests\n"))
    }

    /// Each bundle's test process gets the macOS SDK of the selected developer directory, the one `swift build` uses
    /// when nothing names one, whatever SDKROOT the run inherited: none at all (a shell where xcrun's own default is
    /// the Command Line Tools' SDK), or the Command Line Tools' SDK that `/usr/bin/python3` exports, which can be newer
    /// than the selected Xcode's and for which xcrun names no platform.
    @Test(arguments: [nil, "/Library/Developer/CommandLineTools/SDKs/MacOSX.sdk"])
    func everyBundleGetsTheSelectedDeveloperDirectorysSDKWhateverSDKRootTheRunInherited(inherited: String?) async throws {
        // Arrange
        let repository = try await RunnerStandIns.make()
        defer { try? FileManager.default.removeItem(at: repository.scratch) }
        let bin = try UnitBundles.make(in: repository, named: ["RecorderAlphaTests", "RecorderBetaTests"])
        let sdkLog = repository.scratch.appending(path: "helper-sdk.log")
        let environment = UnitBundles.environment(of: repository, bin: bin, width: 2)
            .merging(["HELPER_SDK_LOG": sdkLog.path(percentEncoded: false)]) { _, new in new }
        var base = ProcessInfo.processInfo.environment.filter { $0.key != "SDKROOT" }
        let selected = try await Tooling.run(
            URL(filePath: "/usr/bin/xcrun"), arguments: ["--sdk", "macosx", "--show-sdk-path"], inheriting: base)
        if let inherited { base["SDKROOT"] = inherited }

        // Act
        let result = try await Tooling.run(repository.runner, arguments: ["unit"], environment: environment, inheriting: base)
        let given = try repository.lines(of: sdkLog).map { $0.components(separatedBy: "\t") }

        // Assert
        #expect(selected.status == 0)
        #expect(result.status == 0, "\(result.standardError)")
        #expect(given.map(\.[0]).sorted() == ["RecorderAlphaTests", "RecorderBetaTests"])
        #expect(given.allSatisfy { $0.last == selected.standardOutput.trimmingCharacters(in: .whitespacesAndNewlines) })
    }

    /// A unit test target of Package.swift without a bundle in the build folder fails the run before any bundle starts,
    /// naming it, since its tests would otherwise not run; so does a package whose test targets cannot be read.
    @Test(arguments: [MissingTargets.bundleMissing, .manifestMissing])
    func unitFailsWhenAUnitTargetHasNoBundleOrTheTargetsCannotBeRead(run: MissingTargets) async throws {
        // Arrange
        let repository = try await RunnerStandIns.make()
        defer { try? FileManager.default.removeItem(at: repository.scratch) }
        let bin = try UnitBundles.make(
            in: repository, named: ["RecorderAlphaTests"], targets: ["RecorderAlphaTests", "RecorderBetaTests"])
        if run == .manifestMissing {
            try FileManager.default.removeItem(at: repository.repositoryRoot.appending(path: "Package.swift"))
        }
        let environment = UnitBundles.environment(of: repository, bin: bin, width: 2)

        // Act
        let result = try await Tooling.run(repository.runner, arguments: ["unit"], environment: environment)

        // Assert
        #expect(result.status == 1)
        #expect(result.standardError.contains(run.message(bin: bin)))
        #expect(try repository.lines(of: repository.helperLog).isEmpty)
    }

    /// The runner's take and give-back lines, replayed in the order it wrote them, show every bundle in a numbered place
    /// within the width: at width 2 the first two bundles' stand-in helpers meet on a FIFO (each one's opening waits
    /// for the other), so the run ends only because both ran together. Checked: every place taken is a number in
    /// 0..<2; no line takes a place another bundle holds and no line gives back a place its bundle does not hold; each
    /// bundle takes one place and gives back that same place once; Alpha and Beta hold different places; and Gamma
    /// takes a place only after a bundle gave that place back. A bundle started without reading a place names an
    /// empty place, and a third place in the FIFO lets Gamma take place 2 before any give-back.
    @Test func unitBundlesTakeAndGiveBackNumberedPlacesWithinTheWidth() async throws {
        // Arrange
        let repository = try await RunnerStandIns.make()
        defer { try? FileManager.default.removeItem(at: repository.scratch) }
        let bundles = ["RecorderAlphaTests", "RecorderBetaTests", "RecorderGammaTests"]
        let bin = try UnitBundles.make(in: repository, named: bundles)
        let meeting = repository.scratch.appending(path: "meeting").path(percentEncoded: false)
        let made = try await Tooling.run(URL(filePath: "/usr/bin/mkfifo"), arguments: [meeting])
        #expect(made.status == 0)
        let environment = UnitBundles.environment(of: repository, bin: bin, width: 2).merging([
            "FAKE_HELPER_SIGNALS_RecorderAlphaTests": meeting, "FAKE_HELPER_AWAITS_RecorderBetaTests": meeting,
        ]) { _, new in new }

        // Act
        let result = try await Tooling.run(repository.runner, arguments: ["unit"], environment: environment)
        let launched = try repository.lines(of: repository.helperLog).compactMap { $0.components(separatedBy: "\t").first }
        let replay = PlaceReplay(standardError: result.standardError, label: "unit", width: 2)

        // Assert
        #expect(result.status == 0, "\(result.standardError)")
        #expect(launched.sorted() == bundles)
        #expect(result.standardError.contains("test.sh: unit: 3 bundles, at most 2 at a time"))
        #expect(replay.placesOutsideTheWidth.isEmpty, "\(result.standardError)")
        #expect(replay.takesOfAHeldPlace.isEmpty, "\(result.standardError)")
        #expect(replay.giveBacksOfAPlaceNotHeld.isEmpty, "\(result.standardError)")
        for bundle in bundles {
            #expect(replay.places(takenBy: bundle).count == 1, "\(bundle): \(result.standardError)")
            #expect(replay.places(givenBackBy: bundle) == replay.places(takenBy: bundle), "\(bundle): \(result.standardError)")
        }
        #expect(replay.places(takenBy: "RecorderAlphaTests") != replay.places(takenBy: "RecorderBetaTests"))
        #expect(replay.takesAPlaceGivenBackBefore("RecorderGammaTests"), "\(result.standardError)")
    }

    /// Both bundles take a place before their shells are killed. Alpha leaves a shell descendant alive, and the run
    /// fails while that descendant still waits. It names the bundles it never started and never launches them.
    @Test func aRunWhoseRunningBundlesAllEndWithoutGivingTheirPlacesBackFailsAndNamesTheUnstarted() async throws {
        // Arrange
        let repository = try await RunnerStandIns.make()
        defer { try? FileManager.default.removeItem(at: repository.scratch) }
        let bin = try UnitBundles.make(in: repository, named: ["RecorderAlphaTests", "RecorderBetaTests", "RecorderGammaTests"])
        let descendant = try await AbandonedBundleDescendant(in: repository)
        defer { descendant.release() }
        let runner = repository.runner.path(percentEncoded: false)
        let environment = UnitBundles.environment(of: repository, bin: bin, width: 2).merging([
            "FAKE_HELPER_ENDS_BUNDLE_RecorderAlphaTests": runner, "FAKE_HELPER_ENDS_BUNDLE_RecorderBetaTests": runner,
            "FAKE_HELPER_SIGNALS_RecorderAlphaTests": descendant.meeting, "FAKE_HELPER_AWAITS_RecorderBetaTests": descendant.meeting,
            "ABANDONED_BUNDLE_DESCENDANT": descendant.folder.path(percentEncoded: false),
        ]) { _, new in new }

        // Act
        let result = try await Tooling.run(repository.runner, arguments: ["unit"], environment: environment)
        let launched = try repository.lines(of: repository.helperLog).compactMap { $0.components(separatedBy: "\t").first }

        // Assert
        #expect(result.status == 1)
        #expect(launched.sorted() == ["RecorderAlphaTests", "RecorderBetaTests"])
        #expect(result.standardError.contains(
            "test.sh: unit: every running bundle ended without giving its place back; not started: RecorderGammaTests\n"),
            "\(result.standardError)")
        #expect(!result.standardError.contains("RecorderGammaTests takes place"))
        #expect(FileManager.default.fileExists(atPath: descendant.folder.appending(path: "started").path()))
        #expect(!FileManager.default.fileExists(atPath: descendant.folder.appending(path: "expired").path()),
                "The runner waited for an abandoned descendant to exit.\n\(result.standardError)")
    }

    /// The report's unit total is the time the bundles took together, not the sum of their own times: two bundles that
    /// ran at once from second 0 (30 s and 40 s) and a third from second 30 to 50 make a 50 s unit suite in a 60 s run,
    /// where the sum would be 90 s, over the whole run. The runner's clock (`FABRIC_CLOCK`) prints the reading each
    /// call's start and end are set to, so the result holds whatever order the bundles ended in.
    @Test func theUnitTotalCountsBundlesThatRanAtOnceOnce() async throws {
        // Arrange
        let repository = try await RunnerStandIns.make()
        defer { try? FileManager.default.removeItem(at: repository.scratch) }
        let bin = try UnitBundles.make(in: repository, named: ["RecorderAlphaTests", "RecorderBetaTests", "RecorderGammaTests"])
        let clock = try UnitBundles.clock(in: repository, readings: [
            "start unit-RecorderAlphaTests": 0, "end unit-RecorderAlphaTests": 30,
            "start unit-RecorderBetaTests": 0, "end unit-RecorderBetaTests": 40,
            "start unit-RecorderGammaTests": 30, "end unit-RecorderGammaTests": 50, "run end": 60,
        ])
        let environment = UnitBundles.environment(of: repository, bin: bin, width: 2).merging(clock) { _, new in new }

        // Act
        let result = try await Tooling.run(repository.runner, arguments: ["unit"], environment: environment)
        let report = try JSONDecoder().decode(
            SuiteTotals.self, from: Data(contentsOf: URL(filePath: "\(try UnitBundles.runFolder(of: repository))/test-report.json")))

        // Assert
        #expect(result.status == 0, "\(result.standardError)")
        #expect(report.streams.map(\.seconds).sorted() == [20, 30, 40])
        #expect(Dictionary(uniqueKeysWithValues: report.totals.map { ($0.name, $0.seconds) }) == ["all": 60, "unit": 50])
    }

    /// A bundle that fails fails the unit run, which names it, while the other bundles still run to their end.
    @Test func aFailingBundleFailsTheUnitRunAndIsNamed() async throws {
        // Arrange
        let repository = try await RunnerStandIns.make()
        defer { try? FileManager.default.removeItem(at: repository.scratch) }
        let bin = try UnitBundles.make(in: repository, named: UnitBundles.unit)
        let environment = UnitBundles.environment(of: repository, bin: bin, width: 2)
            .merging(["FAKE_HELPER_STATUS_RecorderBetaTests": "1"]) { _, new in new }

        // Act
        let result = try await Tooling.run(repository.runner, arguments: ["unit"], environment: environment)

        // Assert
        #expect(result.status == 1)
        #expect(result.standardError.contains("test.sh: unit: failed bundles: RecorderBetaTests\n"))
        #expect(result.standardError.contains("unit-RecorderBetaTests: swift test exited 1"))
        #expect(try repository.lines(of: repository.helperLog).count == UnitBundles.unit.count)
    }

    /// Each bundle's test process runs under a no-progress watchdog of its own, as one `swift test` call does (the
    /// runner's hang guard): at the default width the Alpha bundle's stand-in stops ending tests, fires its watchdog and
    /// blocks, and the watchdog stops it with SIGTERM and writes `hang-unit-RecorderAlphaTests.json`. Every unfinished
    /// Alpha test is a hang work item of `unit-RecorderAlphaTests` with exactly the waits its journal still held, the
    /// other bundles run to their end and keep their outcomes, every bundle gives its place back, and the run fails
    /// naming only Alpha. A bundle run without the watchdog sends the alarm to a shell instead: nothing stops the stand-in
    /// and no hang is reported.
    @Test func aHangingBundleIsStoppedByItsOwnWatchdogWithItsPendingWaitsWhileTheOtherBundlesFinish() async throws {
        // Arrange
        let repository = try await RunnerStandIns.make()
        defer { try? FileManager.default.removeItem(at: repository.scratch) }
        let bin = try UnitBundles.make(in: repository, named: UnitBundles.unit)
        let hanging = try await HangingBundle(in: repository, bin: bin)
        defer { hanging.release() }

        // Act
        let result = try await Tooling.run(repository.runner, arguments: ["unit"], environment: hanging.environment)
        let run = try UnitBundles.runFolder(of: repository)
        let report = try JSONDecoder().decode(
            BundleRunReport.self, from: Data(contentsOf: URL(filePath: "\(run)/test-report.json")))
        let unfinished = try JSONDecoder().decode(
            [BundleWorkItem].self, from: Data(contentsOf: repository.repositoryRoot.appending(path: "build/test-work-items.json"))
        ).filter { $0.kind == "unfinished" }
        let launched = try repository.lines(of: repository.helperLog).compactMap { $0.components(separatedBy: "\t").first }
        let replay = PlaceReplay(standardError: result.standardError, label: "unit", width: 4)
        let standIn = try #require(try repository.lines(of: repository.hangLog).first)
        let alive = try await Tooling.run(URL(filePath: "/bin/ps"), arguments: ["-p", standIn])

        // Assert
        #expect(result.status == 1)
        #expect(result.standardError.contains("test.sh: unit: 5 bundles, at most 4 at a time"))
        #expect(result.standardOutput.contains(
            "test.sh: HANG no test ended for 86400 s: stopped swift test (1 processes) with SIGTERM "
                + "(report: \(run)/hang-unit-RecorderAlphaTests.json)"), "\(result.standardOutput)")
        #expect(FileManager.default.fileExists(atPath: "\(run)/hang-unit-RecorderAlphaTests.json"))
        #expect(report.streams.filter { $0.hang != nil }.map(\.label) == ["unit-RecorderAlphaTests"])
        #expect(report.streams.first { $0.label == "unit-RecorderAlphaTests" }?.hang?.stoppedWith == "SIGTERM")
        #expect(Dictionary(
            unfinished.map { ($0.testID, $0.pendingWaits ?? ["not stopped by the watchdog"]) }, uniquingKeysWith: { first, _ in first })
            == HangingBundle.pendingWaits)
        #expect(unfinished.count == HangingBundle.pendingWaits.count)
        #expect(unfinished.allSatisfy { $0.suite == "unit-RecorderAlphaTests" && $0.stoppedBy == "watchdog" })
        #expect(report.tests.first { $0.id == RunnerHangGuardTests.beta }?.outcome == "passed")
        #expect(result.standardError.contains("test.sh: unit: failed bundles: RecorderAlphaTests\n"), "\(result.standardError)")
        #expect(launched.sorted() == UnitBundles.unit.sorted())
        for bundle in UnitBundles.unit {
            #expect(replay.places(takenBy: bundle).count == 1, "\(bundle): \(result.standardError)")
            #expect(replay.places(givenBackBy: bundle) == replay.places(takenBy: bundle), "\(bundle): \(result.standardError)")
        }
        #expect(alive.status == 1)
    }

    /// A bundle none of whose tests the selection matches exits with Swift Testing's EXIT_NO_TESTS_FOUND (69), which
    /// `swift test` never passes on: with no test started in its stream it passed, and a run in which no bundle
    /// started a test says so. A bundle that started tests and exits 69 failed.
    @Test(arguments: [NoMatchCase.nothingStarted, .testsStarted])
    func aBundleExitingWithNoTestsFoundPassesOnlyWhenItStartedNoTest(run: NoMatchCase) async throws {
        // Arrange
        let repository = try await RunnerStandIns.make()
        defer { try? FileManager.default.removeItem(at: repository.scratch) }
        let bin = try UnitBundles.make(in: repository, named: ["RecorderBetaTests"])
        var environment = UnitBundles.environment(of: repository, bin: bin, width: 2)
            .merging(["FAKE_HELPER_STATUS_RecorderBetaTests": "69"]) { _, new in new }
        if run == .testsStarted {
            let stream = repository.scratch.appending(path: "beta.jsonl")
            try EventStream.recorded("recorded-parallel").onlyBundle(of: "RecorderBetaTests").write(to: stream)
            environment["FAKE_HELPER_EVENTS_RecorderBetaTests"] = stream.path(percentEncoded: false)
        }

        // Act
        let result = try await Tooling.run(repository.runner, arguments: ["unit"], environment: environment)

        // Assert
        #expect(result.status == (run == .nothingStarted ? 0 : 1), "\(result.standardError)")
        #expect(result.standardError.contains("test.sh: NOTICE suite unit matched no tests") == (run == .nothingStarted))
    }

    /// At width 1, with --coverage (SwiftPM merges the profiles) and in `cost` (one test at a time), `unit` is one
    /// `swift test` call that runs the bundles one after another, and no bundle is launched on its own.
    @Test(arguments: [
        SerialUnitRun(arguments: ["unit"], width: 1),
        SerialUnitRun(arguments: ["unit", "--coverage"], width: 4),
        SerialUnitRun(arguments: ["cost", "unit"], width: 4),
    ])
    func unitIsOneSwiftTestCallWhenItMustNotSplitIntoBundles(run: SerialUnitRun) async throws {
        // Arrange
        let repository = try await RunnerStandIns.make()
        defer { try? FileManager.default.removeItem(at: repository.scratch) }
        let bin = try UnitBundles.make(in: repository, named: UnitBundles.unit)
        let environment = UnitBundles.environment(of: repository, bin: bin, width: run.width)

        // Act
        _ = try await Tooling.run(repository.runner, arguments: run.arguments, environment: environment)

        // Assert
        #expect(try repository.lines(of: repository.swiftLog).filter { $0.hasPrefix("test ") }.count == 1)
        #expect(try repository.lines(of: repository.helperLog).isEmpty)
    }

    /// The bundles `unit` never launches are exactly the targets `run_suite` names for another suite, plus the opt-in
    /// platform checks, so no target's tests run twice in `all` and none falls out of it.
    @Test func bundlesUnitNeverLaunchesAreTheTargetsOfOtherSuites() throws {
        // Arrange
        let text = try String(contentsOf: Tooling.script("test.sh"), encoding: .utf8)

        // Act
        let block = try #require(text.firstMatch(of: #/\nNON_UNIT_BUNDLES=\(([^)]*)\)/#)?.output.1)
        let listed = Set(block.split(whereSeparator: \.isWhitespace).map(String.init))

        // Assert
        #expect(listed == Set(try RunnerSuites.targetsNamedInRunSuite().keys).union(["FabricPlatformChecks"]))
    }

    /// A width that is not a whole number of at least one is refused before anything starts.
    @Test(arguments: ["0", "two", "-1"])
    func unitBundleWidthMustBeAPositiveWholeNumber(width: String) async throws {
        // Arrange
        let repository = try await RunnerStandIns.make()
        defer { try? FileManager.default.removeItem(at: repository.scratch) }
        let environment = repository.environment.merging(["FABRIC_UNIT_BUNDLE_WIDTH": width]) { _, new in new }

        // Act
        let result = try await Tooling.run(repository.runner, arguments: ["unit"], environment: environment)

        // Assert
        #expect(result.status == 1)
        #expect(result.standardError.contains("test.sh: FABRIC_UNIT_BUNDLE_WIDTH must be a whole number, at least 1"))
        #expect(try repository.lines(of: repository.swiftLog).isEmpty)
    }
}

/// Whether the stand-in bundle that exits 69 started tests in its stream.
enum NoMatchCase: Sendable, CustomTestStringConvertible {
    /// Its stream is a run without tests.
    case nothingStarted
    /// Its stream holds a bundle's passing tests.
    case testsStarted

    /// The case's name.
    var testDescription: String { self == .nothingStarted ? "no test started" : "tests started" }
}

/// Extra arguments of a unit run and how each bundle's helper call must spell them.
struct HelperSpelling: Sendable, CustomTestStringConvertible {
    /// The runner's extra arguments, as `swift test` takes them.
    let extra: [String]
    /// The words the helper call must end its arguments with, before the stream and report options.
    let helper: [String]

    /// The extra arguments.
    var testDescription: String { extra.joined(separator: " ") }
}

/// How the package's unit test targets fail to match the build folder.
enum MissingTargets: Sendable, CustomTestStringConvertible {
    /// A unit target of the manifest has no bundle in the build folder.
    case bundleMissing
    /// The repository has no Package.swift, so scripts/test-targets.py cannot read its test targets.
    case manifestMissing

    /// What the runner says with the build folder `bin`.
    func message(bin: String) -> String {
        switch self {
        case .bundleMissing: "test.sh: unit test targets without a bundle in \(bin): RecorderBetaTests\n"
        case .manifestMissing: "test.sh: cannot read the package's test targets (scripts/test-targets.py)\n"
        }
    }

    /// The case's name.
    var testDescription: String { self == .bundleMissing ? "a target without a bundle" : "no manifest" }
}

/// A unit run that must stay one `swift test` call.
struct SerialUnitRun: Sendable, CustomTestStringConvertible {
    /// The runner's arguments.
    let arguments: [String]
    /// The `FABRIC_UNIT_BUNDLE_WIDTH` of the run.
    let width: Int

    /// The arguments and the width.
    var testDescription: String { "\(arguments.joined(separator: " ")) at width \(width)" }
}

/// The part of the JSON report that holds each call's seconds and each suite's total.
struct SuiteTotals: Decodable {
    /// One call of the run.
    struct Call: Decodable {
        /// The seconds the call took.
        let seconds: Double
    }

    /// One suite's, the whole run's or lint's total.
    struct Total: Decodable {
        /// The suite, `all` or `lint`.
        let name: String
        /// Its seconds.
        let seconds: Double
    }

    /// Every call of the run.
    let streams: [Call]
    /// The totals the report states against scripts/test-budgets.txt.
    let totals: [Total]
}

/// Starts a shell descendant inside Alpha's bundle setup and holds it past the death of both bundle shells.
private struct AbandonedBundleDescendant {
    /// The fixture's FIFOs and records of when the descendant started and whether its rescue deadline fired.
    let folder: URL

    /// The FIFO the two testing helpers use to meet before killing their own bundle shells.
    var meeting: String { folder.appending(path: "meeting").path(percentEncoded: false) }

    /// The only write end of the FIFO the descendant waits on. The runner must finish before the test closes it.
    private let holder: FileHandle

    /// Uses the stand-in shell overrides to fork a descendant before Alpha starts its testing helper.
    init(in repository: RunnerStandIns) async throws {
        folder = repository.scratch.appending(path: "abandoned-descendant", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let hold = folder.appending(path: "hold").path(percentEncoded: false)
        let ready = folder.appending(path: "ready").path(percentEncoded: false)
        let meeting = folder.appending(path: "meeting").path(percentEncoded: false)
        let made = try await Tooling.run(URL(filePath: "/usr/bin/mkfifo"), arguments: [hold, ready, meeting])
        guard made.status == 0,
              let holder = FileHandle(forUpdatingAtPath: hold), fcntl(holder.fileDescriptor, F_SETFD, FD_CLOEXEC) == 0
        else {
            throw ToolingError.scratchSetupFailed("cannot make or hold the descendant's FIFOs: \(made.standardError)")
        }
        self.holder = holder
        let overrides = try String(contentsOf: repository.driverOverrides, encoding: .utf8)
        // The descendant detaches from the clock's output so the caller can start Alpha's helper after the ready line.
        // The read's rescue deadline makes the old runner return and fail the assertion instead of hanging the suite.
        let clock = #"""

            runner_clock() {
                if [[ "$1" == "start unit-RecorderAlphaTests" ]]; then
                    local root="$ABANDONED_BUNDLE_DESCENDANT"
                    exec 5<>"$root/ready" || return 1
                    (
                        : > "$root/started"
                        printf 'ready\n' >&5
                        if ! IFS= read -r -t 30 _ < "$root/hold"; then : > "$root/expired"; fi
                    ) </dev/null >/dev/null 2>&1 &
                    IFS= read -r -t 30 _ <&5
                    exec 5>&-
                fi
                printf '%s\n' "$SECONDS"
            }

            """#
        try (overrides + clock).write(to: repository.driverOverrides, atomically: true, encoding: .utf8)
    }

    /// Releases the descendant once the runner's result was checked.
    func release() {
        try? holder.write(contentsOf: Data("release\n".utf8))
        try? holder.close()
    }
}

/// The stand-in environment of a unit run at the runner's default width in which the Alpha bundle's test process does
/// not exit by itself (`FAKE_HELPER_HANGS_RecorderAlphaTests`): its stream is the recorded Alpha bundle cut right after
/// `crashes()` started, its journal holds a wait of `crashes()` still pending and a wait of `fails()` that ended, and
/// the Beta bundle passes its recorded tests. The test process holds the only write end of the FIFO the stand-in reads,
/// so a stand-in that nothing stopped ends at `release()` instead of outliving the test. The watchdog's interval and
/// grace are a day: its own clock decides nothing, the stand-in's alarm fires it and SIGTERM alone stops the stand-in.
struct HangingBundle {
    /// What the report must list for each unfinished Alpha test: the waits still pending for it.
    static let pendingWaits: [String: [String]] = [
        "RecorderAlphaTests.OutcomeTests/crashes()": ["nio-alice to answer sync_once (command 4)"],
        "RecorderAlphaTests.OutcomeTests/cases(value:)": [], "RecorderAlphaTests.OutcomeTests/fails()": [],
        "RecorderAlphaTests.SharedNameTests/same()": [],
        "RecorderAlphaTests.OutcomeTests/knownIssue()": [], "RecorderAlphaTests.OutcomeTests/skipped()": [],
    ]

    /// The runner's environment.
    let environment: [String: String]
    /// The test's read and write opening of the FIFO the stand-in blocks reading.
    private let holder: FileHandle

    /// Writes the streams, the journal and the FIFO into the repository's scratch folder, with the build folder `bin`.
    init(in repository: RunnerStandIns, bin: String) async throws {
        let recorded = try EventStream.recorded("recorded-parallel")
        let alpha = repository.scratch.appending(path: "hanging-alpha.jsonl")
        let beta = repository.scratch.appending(path: "passing-beta.jsonl")
        try recorded.onlyBundle(of: "RecorderAlphaTests")
            .cutAfter(kind: "testStarted", of: "RecorderAlphaTests.OutcomeTests/crashes()").write(to: alpha)
        try recorded.onlyBundle(of: "RecorderBetaTests").write(to: beta)
        let journal = repository.scratch.appending(path: "hanging-alpha-waits.jsonl")
        try [
            #"{"wait":1,"process":51,"test":"RecorderAlphaTests.OutcomeTests/fails()/AlphaTests.swift:29:6","awaits":"scripted-peer to answer emit (command 1)"}"#,
            #"{"wait":2,"process":51,"test":"RecorderAlphaTests.OutcomeTests/crashes()/AlphaTests.swift:45:6","awaits":"nio-alice to answer sync_once (command 4)"}"#,
            #"{"done":1,"process":51}"#,
        ].map { $0 + "\n" }.joined().write(to: journal, atomically: true, encoding: .utf8)
        let fifo = repository.scratch.appending(path: "hanging-alpha.fifo").path(percentEncoded: false)
        let made = try await Tooling.run(URL(filePath: "/usr/bin/mkfifo"), arguments: [fifo])
        guard made.status == 0 else {
            throw ToolingError.scratchSetupFailed("mkfifo: \(made.standardError)")
        }
        // Read and write, so the opening returns at once (a FIFO opened only for writing waits for a reader), and
        // closed on exec, so no child the test process starts keeps a write end of its own.
        guard let holder = FileHandle(forUpdatingAtPath: fifo), fcntl(holder.fileDescriptor, F_SETFD, FD_CLOEXEC) == 0 else {
            throw ToolingError.scratchSetupFailed("cannot hold \(fifo) open for reading and writing")
        }
        self.holder = holder
        try repository.classify("RecorderAlphaTests", as: "unit")
        try repository.classify("RecorderBetaTests", as: "unit")
        // An empty width is the runner's default, whatever the test process inherited.
        environment = repository.environment.merging([
            "FAKE_SWIFT_BIN_PATH": bin, "FABRIC_UNIT_BUNDLE_WIDTH": "",
            "FAKE_HELPER_HANGS_RecorderAlphaTests": fifo,
            "FAKE_HELPER_WAITS_RecorderAlphaTests": journal.path(percentEncoded: false),
            "FAKE_HELPER_EVENTS_RecorderAlphaTests": alpha.path(percentEncoded: false),
            "FAKE_HELPER_EVENTS_RecorderBetaTests": beta.path(percentEncoded: false),
            "FABRIC_WATCHDOG_SECONDS": "86400", "FABRIC_WATCHDOG_GRACE_SECONDS": "86400",
        ]) { _, new in new }
    }

    /// Closes the FIFO's only write end, so a stand-in still reading it reads its end and exits.
    func release() {
        try? holder.close()
    }
}

/// The part of a unit run's JSON report (<run>/test-report.json) that says which calls the watchdog stopped.
struct BundleRunReport: Decodable {
    /// One call of the run.
    struct Call: Decodable {
        /// `unit-<Bundle>` for a bundle's call.
        let label: String
        /// The watchdog's stop, when it stopped the call.
        let hang: Stop?
    }

    /// The watchdog's stop of a call.
    struct Stop: Decodable {
        /// SIGTERM or SIGKILL: the last signal it needed.
        let stoppedWith: String
    }

    /// One judged test.
    struct Test: Decodable {
        /// Its ID without location.
        let id: String
        /// passed, failed, skipped or unfinished.
        let outcome: String
    }

    /// Every call.
    let streams: [Call]
    /// Every judged test.
    let tests: [Test]
}

/// A work item of build/test-work-items.json, with the call it came from.
struct BundleWorkItem: Decodable {
    /// unfinished, slow or flaky.
    let kind: String
    /// The test.
    let testID: String
    /// The call's label, `unit-<Bundle>` for a bundle's.
    let suite: String?
    /// `watchdog` for a test of a call the watchdog stopped.
    let stoppedBy: String?
    /// The waits still pending for it then.
    let pendingWaits: [String]?
}

/// One line in which the runner says a unit bundle took a numbered place or gave it back.
struct PlaceEvent: Equatable, Sendable {
    /// Whether the line takes a place or gives one back.
    enum Kind: Equatable, Sendable {
        /// `<Bundle> takes place N`, written before the bundle starts.
        case take
        /// `<Bundle> gives back place N`, written after the bundle's call ended and before the place goes back.
        case giveBack
    }

    /// What the line says the bundle did.
    let kind: Kind
    /// The bundle's name.
    let bundle: String
    /// The place as the line prints it: a number in a correct run, empty when a bundle started without reading one.
    let place: String
}

/// The take and give-back lines of one unit run, replayed in the order the runner wrote them: each take line is written
/// after its place was read from the runner's FIFO and each give-back line before the place is written back, so on a
/// correct runner the order of the lines is the order in which places changed hands.
struct PlaceReplay {
    /// Every take and give-back line, in the order the run wrote them.
    let events: [PlaceEvent]
    /// The take lines whose place is no number in 0..<width.
    let placesOutsideTheWidth: [PlaceEvent]
    /// The take lines that name a place another bundle held at that point of the replay.
    let takesOfAHeldPlace: [PlaceEvent]
    /// The give-back lines whose bundle did not hold that place at that point of the replay.
    let giveBacksOfAPlaceNotHeld: [PlaceEvent]

    /// Reads the lines `test.sh: <label>: <Bundle> takes place N` and `... gives back place N` of `standardError` and
    /// replays them against the places 0..<width.
    init(standardError: String, label: String, width: Int) {
        let prefix = "test.sh: \(label): "
        var events: [PlaceEvent] = []
        for line in standardError.components(separatedBy: "\n") where line.hasPrefix(prefix) {
            let rest = line.dropFirst(prefix.count)
            if let match = rest.wholeMatch(of: #/(\S+) takes place (.*)/#) {
                events.append(PlaceEvent(kind: .take, bundle: String(match.output.1), place: String(match.output.2)))
            } else if let match = rest.wholeMatch(of: #/(\S+) gives back place (.*)/#) {
                events.append(PlaceEvent(kind: .giveBack, bundle: String(match.output.1), place: String(match.output.2)))
            }
        }
        var held: [String: String] = [:]
        var outside: [PlaceEvent] = []
        var takenWhileHeld: [PlaceEvent] = []
        var givenBackUnheld: [PlaceEvent] = []
        for event in events {
            switch event.kind {
            case .take:
                if !(Int(event.place).map { (0..<width).contains($0) } ?? false) { outside.append(event) }
                if held[event.place] != nil { takenWhileHeld.append(event) }
                held[event.place] = event.bundle
            case .giveBack:
                if held[event.place] != event.bundle { givenBackUnheld.append(event) }
                held[event.place] = nil
            }
        }
        self.events = events
        placesOutsideTheWidth = outside
        takesOfAHeldPlace = takenWhileHeld
        giveBacksOfAPlaceNotHeld = givenBackUnheld
    }

    /// The places `bundle` took, in order.
    func places(takenBy bundle: String) -> [String] {
        events.filter { $0.kind == .take && $0.bundle == bundle }.map(\.place)
    }

    /// The places `bundle` gave back, in order.
    func places(givenBackBy bundle: String) -> [String] {
        events.filter { $0.kind == .giveBack && $0.bundle == bundle }.map(\.place)
    }

    /// Whether `bundle`'s first take names a place that another bundle gave back earlier in the run.
    func takesAPlaceGivenBackBefore(_ bundle: String) -> Bool {
        guard let take = events.firstIndex(where: { $0.kind == .take && $0.bundle == bundle }) else { return false }
        return events[..<take].contains { $0.kind == .giveBack && $0.bundle != bundle && $0.place == events[take].place }
    }
}

/// A stand-in build folder of test bundles for the runner's unit suite, and the package whose test targets they are.
enum UnitBundles {
    /// Unit bundles: two of the runner's long bundles (launched first, in the order the runner lists them, Search before
    /// Runtime, which their names do not give) and three others, one of them sorting before both long ones.
    static let unit = ["RecorderAlphaTests", "RecorderBetaTests", "FabricRuntimeTests", "FabricSearchTests", "AardvarkTests"]
    /// `unit` in the order the runner launches them.
    static let launchOrder = ["FabricSearchTests", "FabricRuntimeTests", "AardvarkTests", "RecorderAlphaTests", "RecorderBetaTests"]
    /// Bundles of targets other suites run whole.
    static let others = ["FabricIntegrationTests", "FabricAppRoleTests", "FabricPlatformChecks"]

    /// Makes a build folder holding an empty `<name>.xctest` bundle for each of `names` and returns its path, and gives
    /// the throwaway repository scripts/test-targets.py and a Package.swift whose test targets are `targets` (default:
    /// `names`), through the cached dump scripts/test-targets.py reads for it.
    static func make(in repository: RunnerStandIns, named names: [String], targets: [String]? = nil) throws -> String {
        let path = try folder(in: repository, named: names)
        try package(targets ?? names, in: repository)
        return path
    }

    /// Makes a build folder holding an empty `<name>.xctest` bundle for each of `names` and returns its path, leaving
    /// the repository's Package.swift alone.
    static func folder(in repository: RunnerStandIns, named names: [String]) throws -> String {
        let bin = repository.scratch.appending(path: "bin-products", directoryHint: .isDirectory)
        for name in names {
            try FileManager.default.createDirectory(
                at: bin.appending(path: "\(name).xctest/Contents/MacOS", directoryHint: .isDirectory), withIntermediateDirectories: true)
        }
        var path = bin.path(percentEncoded: false)
        if path.hasSuffix("/") { path.removeLast() }
        return path
    }

    /// Writes the throwaway repository's Package.swift, the cached `swift package dump-package` of it that lists
    /// `targets` as its test targets (beside one library), and scripts/test-targets.py, which reads that dump.
    static func package(_ targets: [String], in repository: RunnerStandIns) throws {
        let root = repository.repositoryRoot
        let manifest = Data("// The unit bundle fixture's manifest; scripts/test-targets.py reads its cached dump.\n".utf8)
        try manifest.write(to: root.appending(path: "Package.swift"))
        let entries = [#"{"name": "FabricCore", "type": "regular", "dependencies": [], "path": null}"#]
            + targets.map { #"{"name": "\#($0)", "type": "test", "dependencies": [], "path": null}"# }
        let digest = SHA256.hash(data: manifest).map { ($0 < 16 ? "0" : "") + String($0, radix: 16) }.joined()
        let cache = root.appending(path: ".build/test-targets", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true)
        try Data(#"{"targets": [\#(entries.joined(separator: ", "))]}"#.utf8).write(to: cache.appending(path: "dump-\(digest).json"))
        let script = root.appending(path: "scripts/test-targets.py")
        if !FileManager.default.fileExists(atPath: script.path(percentEncoded: false)) {
            try FileManager.default.copyItem(at: Tooling.script("test-targets.py"), to: script)
        }
    }

    /// The stand-ins' environment with the build folder `bin` and the unit bundle width `width`.
    static func environment(of repository: RunnerStandIns, bin: String, width: Int) -> [String: String] {
        repository.environment.merging(["FAKE_SWIFT_BIN_PATH": bin, "FABRIC_UNIT_BUNDLE_WIDTH": String(width)]) { _, new in new }
    }

    /// Writes a stand-in runner clock (`FABRIC_CLOCK`) that prints the seconds `readings` gives for the reading it is
    /// asked for, 0 for any other, and returns the environment that names it.
    static func clock(in repository: RunnerStandIns, readings: [String: Int]) throws -> [String: String] {
        let table = repository.scratch.appending(path: "clock-readings.tsv")
        try readings.map { "\($0.key)\t\($0.value)\n" }.joined().write(to: table, atomically: true, encoding: .utf8)
        let program = repository.scratch.appending(path: "clock")
        try """
            #!/bin/sh
            awk -F '\\t' -v reading="$1" '$1 == reading { print $2; found = 1 } END { if (!found) print 0 }' "$CLOCK_READINGS"

            """.write(to: program, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: program.path(percentEncoded: false))
        return ["FABRIC_CLOCK": program.path(percentEncoded: false), "CLOCK_READINGS": table.path(percentEncoded: false)]
    }

    /// The one run folder (`.tools/run/<run>`) the runner made.
    static func runFolder(of repository: RunnerStandIns) throws -> String {
        let root = repository.runRoot.path(percentEncoded: false)
        let runs = try FileManager.default.contentsOfDirectory(atPath: root).filter { !$0.hasPrefix(".") }
        let run = try #require(runs.count == 1 ? runs.first : nil)
        return root.hasSuffix("/") ? root + run : root + "/" + run
    }
}
