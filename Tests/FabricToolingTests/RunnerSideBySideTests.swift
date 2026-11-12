import FabricTestScratchTesting
import Foundation
import Testing

/// `scripts/test.sh all` runs its suites side by side when each suite launches its own test processes through the
/// testing helper, keeps each suite's calls, log and exit status, and prints each suite's wall and processor seconds.
/// The stand-in build folder holds empty `*.xctest` folders and the stand-in helper records each launch
/// (``RunnerStandIns``); the throwaway repository has no `Tests` folder, so the calls and locale suites find no target
/// that holds one of their tests and launch nothing.
@Suite(.scratchDirectory)
struct RunnerSideBySideTests {
    /// The system suite's process and the ui suite's meet (the system bundle's stand-in writes a FIFO the ui bundle's
    /// stand-in reads, and a FIFO opens only when both ends do), so the run ends only because the two suites ran at
    /// once. No `swift test` call runs; every suite takes and gives back a place of the `all` pool; the run's manifest
    /// lists each suite's calls in the order of `all`; each suite prints its timing line, with the wall seconds the
    /// runner's clock gives.
    @Test func allRunsItsSuitesSideBySideAndKeepsEachSuitesCalls() async throws {
        // Arrange
        let repository = try await RunnerStandIns.make()
        defer { try? FileManager.default.removeItem(at: repository.scratch) }
        let bin = try UnitBundles.make(in: repository, named: SideBySide.bundles)
        let meeting = try await SideBySide.fifo(in: repository)
        let clock = try UnitBundles.clock(in: repository, readings: ["suite start system": 10, "suite end system": 50])
        let environment = UnitBundles.environment(of: repository, bin: bin, width: 2).merging([
            "FAKE_HELPER_SIGNALS_FabricSystemTests": meeting, "FAKE_HELPER_AWAITS_FabricUITests": meeting,
        ]) { _, new in new }.merging(clock) { _, new in new }

        // Act
        let result = try await Tooling.run(repository.runner, arguments: ["all"], environment: environment)
        let run = try UnitBundles.runFolder(of: repository)
        let labels = try repository.lines(of: URL(filePath: "\(run)/streams.tsv")).map { $0.components(separatedBy: "\t")[0] }
        let replay = PlaceReplay(standardError: result.standardError, label: "all", width: 7)

        // Assert
        #expect(result.status == 0, "\(result.standardError)")
        #expect(result.standardError.contains("test.sh: all: 7 suites, at most 7 at a time"))
        #expect(try repository.lines(of: repository.swiftLog).filter { $0.hasPrefix("test ") }.isEmpty)
        #expect(replay.events.filter { $0.kind == .take }.map(\.bundle) == SideBySide.suites)
        #expect(replay.takesOfAHeldPlace.isEmpty, "\(result.standardError)")
        #expect(labels.filter { !$0.hasPrefix("unit-") } == [
            "integration-FabricIntegrationTests", "integration-FabricCapabilityTests", "interop", "system",
            "ui-FabricUITests", "ui-FabricAppRoleTests",
        ])
        #expect(labels.prefix { $0.hasPrefix("unit-") }.count == UnitBundles.unit.count)
        for suite in SideBySide.suites {
            #expect(result.standardError.contains("test.sh: suite \(suite): "), "\(suite): \(result.standardError)")
        }
        #expect(result.standardError.contains(#/test\.sh: suite system: 40 s wall, [0-9]+\.[0-9] s processor \([0-9]+\.[0-9] cores\)/#))
        #expect(try repository.lines(of: URL(filePath: "\(run)/suite-times.tsv")).count == SideBySide.suites.count)
    }

    /// A suite that fails fails the side-by-side run and is named, while the other suites still run to their end.
    @Test func aFailedSuiteFailsTheSideBySideRunAndIsNamed() async throws {
        // Arrange
        let repository = try await RunnerStandIns.make()
        defer { try? FileManager.default.removeItem(at: repository.scratch) }
        let bin = try UnitBundles.make(in: repository, named: SideBySide.bundles)
        let environment = UnitBundles.environment(of: repository, bin: bin, width: 2)
            .merging(["FAKE_HELPER_STATUS_FabricSystemTests": "1"]) { _, new in new }

        // Act
        let result = try await Tooling.run(repository.runner, arguments: ["all"], environment: environment)
        let launched = try repository.lines(of: repository.helperLog).compactMap { $0.components(separatedBy: "\t").first }

        // Assert
        #expect(result.status == 1)
        #expect(result.standardError.contains("test.sh: suite system failed\n"))
        #expect(!result.standardError.contains("test.sh: suite ui failed"))
        #expect(launched.sorted() == SideBySide.bundles.filter { $0 != "FabricPlatformChecks" }.sorted())
    }

    /// With FABRIC_SUITE_WIDTH=1 the suites run one after another, in the order of `all`: every launch of a suite comes
    /// after every launch of the suite before it.
    @Test func suiteWidthOneRunsTheSuitesOneAfterAnother() async throws {
        // Arrange
        let repository = try await RunnerStandIns.make()
        defer { try? FileManager.default.removeItem(at: repository.scratch) }
        let bin = try UnitBundles.make(in: repository, named: SideBySide.bundles)
        let environment = UnitBundles.environment(of: repository, bin: bin, width: 2)
            .merging(["FABRIC_SUITE_WIDTH": "1"]) { _, new in new }

        // Act
        let result = try await Tooling.run(repository.runner, arguments: ["all"], environment: environment)
        let launched = try repository.lines(of: repository.helperLog).compactMap { $0.components(separatedBy: "\t").first }

        // Assert
        #expect(result.status == 0, "\(result.standardError)")
        #expect(!result.standardError.contains("test.sh: all: "))
        let order = ["FabricIntegrationTests", "FabricInteropTests", "FabricSystemTests", "FabricUITests"]
        let firsts = order.compactMap { launched.firstIndex(of: $0) }
        let lasts = order.compactMap { launched.lastIndex(of: $0) }
        #expect(firsts.count == order.count, "\(launched)")
        #expect(zip(lasts, firsts.dropFirst()).allSatisfy { $0 < $1 }, "\(launched)")
        #expect(launched.prefix(UnitBundles.unit.count).sorted() == UnitBundles.unit.sorted())
    }
}

/// The stand-in build of a side-by-side `all` run.
enum SideBySide {
    /// The suites of `all`, in its order.
    static let suites = ["unit", "integration", "interop", "calls", "system", "ui", "locale"]
    /// The unit bundles and the bundles every other suite names.
    static let bundles = UnitBundles.unit + [
        "FabricIntegrationTests", "FabricCapabilityTests", "FabricInteropTests", "FabricSystemTests", "FabricUITests",
        "FabricAppRoleTests", "FabricPlatformChecks",
    ]

    /// Makes a FIFO in the throwaway repository's scratch folder and returns its path.
    static func fifo(in repository: RunnerStandIns) async throws -> String {
        let path = repository.scratch.appending(path: "meeting").path(percentEncoded: false)
        let made = try await Tooling.run(URL(filePath: "/usr/bin/mkfifo"), arguments: [path])
        guard made.status == 0 else { throw ToolingError.scratchSetupFailed("mkfifo \(path): \(made.standardError)") }
        return path
    }
}
