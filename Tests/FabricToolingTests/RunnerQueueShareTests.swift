import FabricTestScratchTesting
import Foundation
import Testing

/// The machine queue's share for a test job bounds the whole run of `scripts/test.sh`: `FABRIC_TEST_PROCESSES` test
/// processes at once, each running `FABRIC_TEST_WIDTH` tests at once (both set by .tools/testq/q). 2026-11-17: the queue
/// gave only Swift Testing's own width, which the runner unsets, and one design run had 16 test processes at once. The
/// stand-in helper records the width each bundle was given (``RunnerStandIns``).
@Suite(.scratchDirectory)
struct RunnerQueueShareTests {
    /// The share sets how many unit bundles run at once and the width each one gets; a bundle width set by name is
    /// kept; a share of one process still runs the bundles as their own processes, two at a time (a width of one would
    /// make `unit` one `swift test` call); and the caller's own Swift Testing width never reaches a bundle.
    @Test(arguments: [
        ShareCase(processes: "2", width: "3", bundleWidth: "", places: 2, given: "3"),
        ShareCase(processes: "1", width: "2", bundleWidth: "", places: 2, given: "2"),
        ShareCase(processes: "2", width: "", bundleWidth: "4", places: 4, given: "unset"),
        ShareCase(processes: "", width: "", bundleWidth: "", places: 4, given: "unset"),
    ])
    func theQueuesShareBoundsTheUnitBundlesAndTheWidthEachGets(share: ShareCase) async throws {
        // Arrange
        let repository = try await RunnerStandIns.make()
        defer { try? FileManager.default.removeItem(at: repository.scratch) }
        let bin = try UnitBundles.make(in: repository, named: UnitBundles.unit)
        let widthLog = repository.scratch.appending(path: "helper-width.log")
        let environment = repository.environment.merging([
            "FAKE_SWIFT_BIN_PATH": bin, "FABRIC_UNIT_BUNDLE_WIDTH": share.bundleWidth,
            "FABRIC_TEST_PROCESSES": share.processes, "FABRIC_TEST_WIDTH": share.width,
            "SWT_EXPERIMENTAL_MAXIMUM_PARALLELIZATION_WIDTH": "9",
            "HELPER_WIDTH_LOG": widthLog.path(percentEncoded: false),
        ]) { _, new in new }

        // Act
        let result = try await Tooling.run(repository.runner, arguments: ["unit"], environment: environment)
        let given = try repository.lines(of: widthLog).map { $0.components(separatedBy: "\t") }
        let replay = PlaceReplay(standardError: result.standardError, label: "unit", width: share.places)

        // Assert
        #expect(result.status == 0, "\(result.standardError)")
        #expect(result.standardError.contains("test.sh: unit: 5 bundles, at most \(share.places) at a time"))
        #expect(replay.placesOutsideTheWidth.isEmpty, "\(result.standardError)")
        #expect(try repository.lines(of: repository.swiftLog).filter { $0.hasPrefix("test ") }.isEmpty)
        #expect(given.map(\.[0]).sorted() == UnitBundles.unit.sorted())
        #expect(given.allSatisfy { $0.last == share.given }, "\(given)")
    }

    /// A pool that runs fewer processes at once than its places gives the rest of its share to their width: one
    /// bundle under a share of 2 processes of width 3 runs at width 6, two bundles at width 3 each.
    @Test(arguments: zip([["RecorderAlphaTests"], ["RecorderAlphaTests", "RecorderBetaTests"]], ["6", "3"]))
    func aPoolOfFewerProcessesThanItsPlacesGivesTheRestToTheirWidth(bundles: [String], given: String) async throws {
        // Arrange
        let repository = try await RunnerStandIns.make()
        defer { try? FileManager.default.removeItem(at: repository.scratch) }
        let bin = try UnitBundles.make(in: repository, named: bundles)
        let widthLog = repository.scratch.appending(path: "helper-width.log")
        let environment = repository.environment.merging([
            "FAKE_SWIFT_BIN_PATH": bin, "FABRIC_UNIT_BUNDLE_WIDTH": "", "FABRIC_TEST_PROCESSES": "2", "FABRIC_TEST_WIDTH": "3",
            "HELPER_WIDTH_LOG": widthLog.path(percentEncoded: false),
        ]) { _, new in new }

        // Act
        let result = try await Tooling.run(repository.runner, arguments: ["unit"], environment: environment)
        let widths = try repository.lines(of: widthLog).map { $0.components(separatedBy: "\t") }

        // Assert
        #expect(result.status == 0, "\(result.standardError)")
        #expect(widths.map(\.[0]).sorted() == bundles.sorted())
        #expect(widths.allSatisfy { $0.last == given }, "\(widths)")
    }

    @Test(arguments: zip(["1", "4"], ["4", "1"]))
    func aSelectedLaneUsesTheSmallerOfItsReservationAndTheLimiterShare(reserved: String, granted: String) async throws {
        // Arrange
        let rig = try await RunnerPrebuiltTests.Rig.make()
        defer { rig.remove() }
        let bin = try UnitBundles.make(in: rig.standIns, named: UnitBundles.unit)
        _ = try await rig.standIns.git(["add", "-A"])
        _ = try await rig.standIns.git(["commit", "-q", "-m", "Add the test bundles"])
        let prebuild = try await rig.prebuild()
        let environment = [
            "FAKE_SWIFT_BIN_PATH": bin, "FABRIC_UNIT_BUNDLE_WIDTH": "8",
            "FABRIC_TEST_PROCESS_LIMIT": reserved, "FABRIC_TEST_PROCESSES": granted,
        ]

        // Act
        let result = try await rig.suite("unit", "--prebuilt-only", environment: environment)
        let places = PlaceReplay(standardError: result.standardError, label: "unit", width: 1)

        // Assert
        #expect(prebuild.status == 0, "\(prebuild.standardError)")
        #expect(result.status == 0, "\(result.standardError)")
        #expect(result.standardError.contains("test.sh: unit: 5 bundles, at most 1 at a time"))
        #expect(places.placesOutsideTheWidth.isEmpty, "\(result.standardError)")
        #expect(try rig.tests().isEmpty)
        #expect(try rig.builds().count == 1)
    }

    /// `all` divides the share among the suites it runs side by side: three processes run three suites at once, one
    /// process each (the unit suite two, as above), so the run never has more test processes than its share and two.
    /// Each suite's own lines are in its log, which the runner prints on its standard output.
    @Test func allDividesTheShareAmongTheSuitesItRunsSideBySide() async throws {
        // Arrange
        let repository = try await RunnerStandIns.make()
        defer { try? FileManager.default.removeItem(at: repository.scratch) }
        let bin = try UnitBundles.make(in: repository, named: SideBySide.bundles)
        let environment = UnitBundles.environment(of: repository, bin: bin, width: 2).merging([
            "FABRIC_UNIT_BUNDLE_WIDTH": "", "FABRIC_TEST_PROCESSES": "3",
        ]) { _, new in new }

        // Act
        let result = try await Tooling.run(repository.runner, arguments: ["all"], environment: environment)
        let replay = PlaceReplay(standardError: result.standardError, label: "all", width: 3)
        let output = result.standardOutput + result.standardError

        // Assert
        #expect(result.status == 0, "\(result.standardError)")
        #expect(result.standardError.contains("test.sh: all: 7 suites, at most 3 at a time"))
        #expect(replay.placesOutsideTheWidth.isEmpty, "\(result.standardError)")
        #expect(output.contains("test.sh: unit: 5 bundles, at most 2 at a time"), "\(output)")
        #expect(output.contains("test.sh: integration: 2 test processes, at most 1 at a time"), "\(output)")
    }

    /// A share that is not a whole number of at least one is refused before anything starts.
    @Test(arguments: [["FABRIC_TEST_PROCESSES": "0"], ["FABRIC_TEST_PROCESSES": "two"], ["FABRIC_TEST_WIDTH": "0"], ["FABRIC_TEST_WIDTH": "-1"]])
    func aShareMustBeAPositiveWholeNumber(share: [String: String]) async throws {
        // Arrange
        let repository = try await RunnerStandIns.make()
        defer { try? FileManager.default.removeItem(at: repository.scratch) }
        let environment = repository.environment.merging(share) { _, new in new }

        // Act
        let result = try await Tooling.run(repository.runner, arguments: ["unit"], environment: environment)

        // Assert
        #expect(result.status == 1)
        #expect(result.standardError.contains("test.sh: \(share.keys.first ?? "") must be a whole number, at least 1"))
        #expect(try repository.lines(of: repository.swiftLog).isEmpty)
    }
}

/// One share the queue can give a run of `unit`, and what each bundle must get.
struct ShareCase: Sendable, CustomTestStringConvertible {
    /// `FABRIC_TEST_PROCESSES`, empty for none.
    let processes: String
    /// `FABRIC_TEST_WIDTH`, empty for none.
    let width: String
    /// `FABRIC_UNIT_BUNDLE_WIDTH`, empty for none.
    let bundleWidth: String
    /// How many bundles may run at once.
    let places: Int
    /// The width every bundle's process must be given, or `unset`.
    let given: String

    var testDescription: String {
        "processes \(processes.isEmpty ? "-" : processes), width \(width.isEmpty ? "-" : width), bundle width \(bundleWidth.isEmpty ? "-" : bundleWidth)"
    }
}
