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
    /// suite's one selection (the printed `unit` call's, a caller's filter ANDed in), its own stream and xUnit report,
    /// the long bundles first; no `swift test` call runs, and the
    /// bundles' logs are merged into the suite's log.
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
        #expect(result.standardError.contains("test.sh: unit: 3 bundles, at most 4 at a time"))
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
            == ["== unit-FabricSyncTests", "== unit-RecorderAlphaTests", "== unit-RecorderBetaTests"])
    }

    /// Two bundles run at once when the width allows it: the stand-in helpers of the first two bundles meet on a FIFO
    /// (each one's opening waits for the other), so the run ends only because both ran together; the third bundle
    /// starts once one of them gave its place back.
    @Test func unitBundlesRunAtOnceUpToTheWidth() async throws {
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

        // Assert
        #expect(result.status == 0, "\(result.standardError)")
        #expect(launched.sorted() == bundles)
        #expect(result.standardError.contains("test.sh: unit: 3 bundles, at most 2 at a time"))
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

/// A unit run that must stay one `swift test` call.
struct SerialUnitRun: Sendable, CustomTestStringConvertible {
    /// The runner's arguments.
    let arguments: [String]
    /// The `FABRIC_UNIT_BUNDLE_WIDTH` of the run.
    let width: Int

    /// The arguments and the width.
    var testDescription: String { "\(arguments.joined(separator: " ")) at width \(width)" }
}

/// A stand-in build folder of test bundles for the runner's unit suite.
enum UnitBundles {
    /// Unit bundles, one of them among the runner's long bundles (launched first).
    static let unit = ["RecorderAlphaTests", "RecorderBetaTests", "FabricSyncTests"]
    /// Bundles of targets other suites run whole.
    static let others = ["FabricIntegrationTests", "FabricAppRoleTests", "FabricPlatformChecks"]

    /// Makes a build folder holding an empty `<name>.xctest` bundle for each of `names` and returns its path.
    static func make(in repository: RunnerStandIns, named names: [String]) throws -> String {
        let bin = repository.scratch.appending(path: "bin-products", directoryHint: .isDirectory)
        for name in names {
            try FileManager.default.createDirectory(
                at: bin.appending(path: "\(name).xctest/Contents/MacOS", directoryHint: .isDirectory), withIntermediateDirectories: true)
        }
        var path = bin.path(percentEncoded: false)
        if path.hasSuffix("/") { path.removeLast() }
        return path
    }

    /// The stand-ins' environment with the build folder `bin` and the unit bundle width `width`.
    static func environment(of repository: RunnerStandIns, bin: String, width: Int) -> [String: String] {
        repository.environment.merging(["FAKE_SWIFT_BIN_PATH": bin, "FABRIC_UNIT_BUNDLE_WIDTH": String(width)]) { _, new in new }
    }

    /// The one run folder (`.tools/run/<run>`) the runner made.
    static func runFolder(of repository: RunnerStandIns) throws -> String {
        let root = repository.runRoot.path(percentEncoded: false)
        let runs = try FileManager.default.contentsOfDirectory(atPath: root).filter { !$0.hasPrefix(".") }
        let run = try #require(runs.count == 1 ? runs.first : nil)
        return root.hasSuffix("/") ? root + run : root + "/" + run
    }
}
