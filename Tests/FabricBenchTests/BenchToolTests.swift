import FabricBench
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing

/// `BenchCommand`, `BenchCatalog` and `BenchTool`: the command line `scripts/bench.sh` drives.
@Suite(.scratchDirectory) struct BenchToolTests {
    /// The two commands parse, with and without an output file.
    @Test func commandsParseWithAndWithoutAnOutputFile() throws {
        let name = try ScenarioName("framework.syncBodyGeneration")

        let list = try BenchCommand(arguments: ["list"])
        let toStandardOutput = try BenchCommand(arguments: ["run", "framework.syncBodyGeneration"])
        let toFile = try BenchCommand(arguments: ["run", "framework.syncBodyGeneration", "--out", "/reports/report.json"])

        #expect(list == .list)
        #expect(toStandardOutput == .run(name, destination: .standardOutput))
        #expect(toFile == .run(name, destination: .file(URL(filePath: "/reports/report.json"))))
    }

    /// Anything else is a usage error that keeps the arguments, and a malformed name is reported as such.
    @Test func unknownCommandsAndMalformedNamesAreUsageErrors() {
        let unknown = ["frobnicate", "now"]

        let first = #expect(throws: BenchUsageError.self) { try BenchCommand(arguments: unknown) }
        let missingName = #expect(throws: BenchUsageError.self) { try BenchCommand(arguments: ["run"]) }
        let badName = #expect(throws: BenchUsageError.self) { try BenchCommand(arguments: ["run", "a..b"]) }

        #expect(first == .unrecognised(["frobnicate", "now"]))
        #expect(missingName == .unrecognised(["run"]))
        #expect(badName == .invalidScenarioName(.emptySegment("a..b")))
    }

    /// The catalog lists the framework scenarios with distinct names and finds each by name.
    @Test func catalogListsFrameworkScenariosAndFindsThemByName() throws {
        let wanted = try ScenarioName("framework.timelineSeeding")

        let names = try BenchCatalog.scenarios().map(\.name.rawValue)
        let found = try BenchCatalog.scenario(named: wanted)
        let unknown = #expect(throws: BenchCatalogError.self) {
            try BenchCatalog.scenario(named: ScenarioName("nobody.registered.this"))
        }

        #expect(names.contains("framework.syncBodyGeneration"))
        #expect(names.contains("framework.timelineSeeding"))
        #expect(Set(names).count == names.count)
        #expect(found.name == wanted)
        #expect(unknown == .unknownScenario(try ScenarioName("nobody.registered.this")))
    }

    /// Running a scenario writes a report file for that scenario with the plan's number of measured runs,
    /// and exits with success.
    @Test func runningAScenarioWritesItsReportFile() async throws {
        let folder = try TestScratch.newFolder(named: "bench-report")
        let file = folder.appending(path: "report.json")
        let command = BenchCommand.run(try ScenarioName("framework.syncBodyGeneration"), destination: .file(file))

        let status = await BenchTool.execute(command)
        let report = try JSONDecoder().decode(ScenarioReport.self, from: Data(contentsOf: file))

        #expect(status == .success)
        #expect(report.scenario == "framework.syncBodyGeneration")
        #expect(report.runs == MeasurementPlan.standard.measuredRuns)
        #expect(report.unit == .nanoseconds)
        #expect(report.minimum <= report.median)
        #expect(report.median <= report.maximum)
    }

    /// An unknown scenario exits with the failure status and writes no report.
    @Test func runningAnUnknownScenarioFailsWithoutAReport() async throws {
        let file = try TestScratch.newFolder(named: "bench-missing").appending(path: "report.json")
        let command = BenchCommand.run(try ScenarioName("nobody.registered.this"), destination: .file(file))

        let status = await BenchTool.execute(command)

        #expect(status == .failure)
        #expect(!FileManager.default.fileExists(atPath: file.path(percentEncoded: false)))
    }

    /// A malformed command line exits with the usage status.
    @Test func malformedCommandLineExitsWithTheUsageStatus() async {
        let arguments = ["run"]

        let status = await BenchTool.run(arguments: arguments)

        #expect(status == .usage)
    }
}
