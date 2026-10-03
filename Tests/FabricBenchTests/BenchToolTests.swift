import FabricBench
import Foundation
import Testing

/// `BenchCommand`, `BenchCatalog` and `BenchTool`: the command line `scripts/bench.sh` drives.
struct BenchToolTests {
    /// The two commands parse, with and without an output file.
    @Test func commandsParseWithAndWithoutAnOutputFile() throws {
        // Arrange
        let name = try ScenarioName("framework.syncBodyGeneration")

        // Act
        let list = try BenchCommand(arguments: ["list"])
        let toStandardOutput = try BenchCommand(arguments: ["run", "framework.syncBodyGeneration"])
        let toFile = try BenchCommand(arguments: ["run", "framework.syncBodyGeneration", "--out", "/tmp/report.json"])

        // Assert
        #expect(list == .list)
        #expect(toStandardOutput == .run(name, destination: .standardOutput))
        #expect(toFile == .run(name, destination: .file(URL(filePath: "/tmp/report.json"))))
    }

    /// Anything else is a usage error that keeps the arguments, and a malformed name is reported as such.
    @Test func unknownCommandsAndMalformedNamesAreUsageErrors() {
        // Arrange
        let unknown = ["frobnicate", "now"]

        // Act
        let first = #expect(throws: BenchUsageError.self) { try BenchCommand(arguments: unknown) }
        let missingName = #expect(throws: BenchUsageError.self) { try BenchCommand(arguments: ["run"]) }
        let badName = #expect(throws: BenchUsageError.self) { try BenchCommand(arguments: ["run", "a..b"]) }

        // Assert
        #expect(first == .unrecognised(["frobnicate", "now"]))
        #expect(missingName == .unrecognised(["run"]))
        #expect(badName == .invalidScenarioName(.emptySegment("a..b")))
    }

    /// The catalog lists the framework scenarios with distinct names and finds each by name.
    @Test func catalogListsFrameworkScenariosAndFindsThemByName() throws {
        // Arrange
        let wanted = try ScenarioName("framework.timelineSeeding")

        // Act
        let names = try BenchCatalog.scenarios().map(\.name.rawValue)
        let found = try BenchCatalog.scenario(named: wanted)
        let unknown = #expect(throws: BenchCatalogError.self) {
            try BenchCatalog.scenario(named: ScenarioName("nobody.registered.this"))
        }

        // Assert
        #expect(names.contains("framework.syncBodyGeneration"))
        #expect(names.contains("framework.timelineSeeding"))
        #expect(Set(names).count == names.count)
        #expect(found.name == wanted)
        #expect(unknown == .unknownScenario(try ScenarioName("nobody.registered.this")))
    }

    /// Running a scenario writes a report file for that scenario with the plan's number of measured runs,
    /// and exits with success.
    @Test func runningAScenarioWritesItsReportFile() async throws {
        // Arrange
        let folder = FileManager.default.temporaryDirectory.appending(path: "fabric-bench-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: "report.json")
        let command = BenchCommand.run(try ScenarioName("framework.syncBodyGeneration"), destination: .file(file))

        // Act
        let status = await BenchTool.execute(command)
        let report = try JSONDecoder().decode(ScenarioReport.self, from: Data(contentsOf: file))

        // Assert
        #expect(status == .success)
        #expect(report.scenario == "framework.syncBodyGeneration")
        #expect(report.runs == MeasurementPlan.standard.measuredRuns)
        #expect(report.medianNanoseconds > 0)
    }

    /// An unknown scenario exits with the failure status and writes no report.
    @Test func runningAnUnknownScenarioFailsWithoutAReport() async throws {
        // Arrange
        let file = FileManager.default.temporaryDirectory.appending(
            path: "fabric-bench-missing-\(UUID().uuidString).json")
        let command = BenchCommand.run(try ScenarioName("nobody.registered.this"), destination: .file(file))

        // Act
        let status = await BenchTool.execute(command)

        // Assert
        #expect(status == .failure)
        #expect(!FileManager.default.fileExists(atPath: file.path(percentEncoded: false)))
    }

    /// A malformed command line exits with the usage status.
    @Test func malformedCommandLineExitsWithTheUsageStatus() async {
        // Arrange
        let arguments = ["run"]

        // Act
        let status = await BenchTool.run(arguments: arguments)

        // Assert
        #expect(status == .usage)
    }
}
