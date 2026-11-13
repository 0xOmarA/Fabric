import FabricTestScratchTesting
import Foundation
import Testing

/// A run of one suite builds only the test targets it launches (`swift build --target` each) and the executables their
/// tests start, so a helper running one suite does not compile the whole package; `all` still builds everything. The
/// stand-in `swift` records each call (``RunnerStandIns``); the stand-in build folder holds only the bundles named.
@Suite(.scratchDirectory)
struct RunnerBuildScopeTests {
    /// `unit` with a filter that names one target builds and launches that target alone, and a unit target whose bundle
    /// is missing from the build folder does not stop it.
    @Test func unitFilteredToATargetBuildsAndLaunchesOnlyThatTarget() async throws {
        // Arrange
        let repository = try await RunnerStandIns.make()
        defer { try? FileManager.default.removeItem(at: repository.scratch) }
        let bin = try UnitBundles.make(in: repository, named: ["RecorderAlphaTests"], targets: UnitBundles.unit)
        let environment = UnitBundles.environment(of: repository, bin: bin, width: 2)

        // Act
        let result = try await Tooling.run(
            repository.runner, arguments: ["unit", "--", "--filter", "^RecorderAlphaTests\\."], environment: environment)
        let builds = try repository.lines(of: repository.swiftLog).filter { $0.hasPrefix("build ") && !$0.contains("--show-bin-path") }
        let launched = try repository.lines(of: repository.helperLog).compactMap { $0.components(separatedBy: "\t").first }

        // Assert
        #expect(result.status == 0, "\(result.standardError)")
        #expect(builds.map { $0.components(separatedBy: " ").prefix(3).joined(separator: " ") } == ["build --target RecorderAlphaTests"])
        #expect(launched == ["RecorderAlphaTests"])
    }

    /// A suite that launches its own test processes builds each bundle it launches and the executables its tests start
    /// (the capability tests start FabricHost), never the whole package.
    @Test func integrationBuildsItsBundlesAndTheHostItsTestsStart() async throws {
        // Arrange
        let repository = try await RunnerStandIns.make()
        defer { try? FileManager.default.removeItem(at: repository.scratch) }
        let bin = try UnitBundles.make(
            in: repository, named: ["FabricIntegrationTests", "FabricCapabilityTests"], targets: SideBySide.bundles)
        let environment = UnitBundles.environment(of: repository, bin: bin, width: 2)

        // Act
        let result = try await Tooling.run(repository.runner, arguments: ["integration"], environment: environment)
        let builds = try repository.lines(of: repository.swiftLog).filter { $0.hasPrefix("build ") && !$0.contains("--show-bin-path") }

        // Assert
        #expect(result.status == 0, "\(result.standardError)")
        #expect(Set(builds.map { $0.components(separatedBy: " ").prefix(3).joined(separator: " ") }) == [
            "build --target FabricIntegrationTests", "build --target FabricCapabilityTests", "build --target FabricHost",
        ])
    }

    /// `all` builds the whole package with every test target, as lint's L6 reads the symbol graphs of every module.
    @Test func allBuildsEverything() async throws {
        // Arrange
        let repository = try await RunnerStandIns.make()
        defer { try? FileManager.default.removeItem(at: repository.scratch) }
        let bin = try UnitBundles.make(in: repository, named: SideBySide.bundles)
        let environment = UnitBundles.environment(of: repository, bin: bin, width: 2)

        // Act
        let result = try await Tooling.run(repository.runner, arguments: ["all"], environment: environment)
        let builds = try repository.lines(of: repository.swiftLog).filter { $0.hasPrefix("build ") && !$0.contains("--show-bin-path") }

        // Assert
        #expect(result.status == 0, "\(result.standardError)")
        #expect(builds.map { $0.components(separatedBy: " ").prefix(2).joined(separator: " ") } == ["build --build-tests"])
    }

    /// Every test target whose tests find FabricHost (`HostExecutable`, FABRIC_HOST_BIN) lists it among the executables
    /// the runner builds with it, and the system tests, which also start the app beside it, list the app.
    @Test func everyTargetThatStartsTheHostListsItInTheRunner() throws {
        // Arrange
        let tests = Tooling.repositoryRoot.appending(path: "Tests", directoryHint: .isDirectory)
        let targets = try FileManager.default.contentsOfDirectory(atPath: tests.path(percentEncoded: false))
            .filter { $0.hasPrefix("Fabric") && $0.hasSuffix("Tests") && $0 != "FabricToolingTests" }

        // Act
        let starting = try targets.filter { target in
            let folder = tests.appending(path: target, directoryHint: .isDirectory)
            let files = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil)?
                .compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" } ?? []
            return try files.contains { file in
                let text = try String(contentsOf: file, encoding: .utf8)
                return text.contains("HostExecutable") || text.contains("FABRIC_HOST_BIN")
            }
        }
        let runner = try String(contentsOf: Tooling.script("test.sh"), encoding: .utf8)
        let table = try #require(runner.firstMatch(of: #/\nRUNTIME_EXECUTABLES=\(([^)]*)\)/#)?.output.1)
        let listed = Dictionary(uniqueKeysWithValues: table.matches(of: #/\x{22}([A-Za-z]+):([A-Za-z ]+)\x{22}/#).map {
            (String($0.output.1), Set($0.output.2.split(separator: " ").map(String.init)))
        })

        // Assert
        #expect(!starting.isEmpty)
        #expect(starting.filter { listed[$0]?.contains("FabricHost") != true }.sorted() == [])
        #expect(listed["FabricSystemTests"]?.contains("Fabric") == true)
    }
}
