import FabricTestScratchTesting
import Foundation
import Testing

/// `scripts/prebuild.sh` records the whole-package test build and an optional gui-suite bundle.
/// `scripts/test.sh <suite> --prebuilt` reuses the build while the record holds, and system assembles a bundle if
/// the record has none. A changed tree, file, or build database invalidates the record.
/// `--prebuilt-only` fails instead of building. The stand-in `swift` rewrites the stand-in
/// build database on every build, as the build system does (``RunnerStandIns``).
@Suite(.scratchDirectory)
struct RunnerPrebuiltTests {
    /// After prebuild --with-bundle, `unit` and `system` with --prebuilt make no build and no assembly, and `system` hands its
    /// tests the recorded bundle.
    @Test func suitesAfterAPrebuildBuildAndAssembleNothing() async throws {
        // Arrange
        let rig = try await Rig.make()
        defer { rig.remove() }
        let prebuild = try await rig.prebuild(withBundle: true)
        let buildsBefore = try rig.builds().count
        let assembliesBefore = try rig.assemblies().count

        // Act
        let unit = try await rig.suite("unit", "--prebuilt")
        let system = try await rig.suite("system", "--prebuilt")

        // Assert
        #expect(prebuild.status == 0, "\(prebuild.standardError)")
        #expect(buildsBefore == 1)
        #expect(assembliesBefore == 1)
        #expect(unit.status == 0, "\(unit.standardError)")
        #expect(system.status == 0, "\(system.standardError)")
        #expect(try rig.builds().count == buildsBefore)
        #expect(try rig.assemblies().count == assembliesBefore)
        #expect(unit.standardError.contains("--prebuilt: the recorded whole-package build of this tree holds; building nothing"))
        #expect(system.standardError.contains("--prebuilt: the recorded whole-package build of this tree holds; building nothing"))
    }

    @Test func defaultPrebuildLeavesTheBundleToSystem() async throws {
        // Arrange
        let rig = try await Rig.make()
        defer { rig.remove() }
        let prebuild = try await rig.prebuild()

        // Act
        let unit = try await rig.suite("unit", "--prebuilt-only")
        let assembliesAfterUnit = try rig.assemblies()
        let system = try await rig.suite("system", "--prebuilt-only")

        // Assert
        #expect(prebuild.status == 0, "\(prebuild.standardError)")
        #expect(unit.status == 0, "\(unit.standardError)")
        #expect(system.status == 0, "\(system.standardError)")
        #expect(assembliesAfterUnit.isEmpty)
        #expect(try rig.builds().count == 1)
        let assemblies = try rig.assemblies()
        #expect(assemblies.count == 1)
        #expect(assemblies.first?.contains("--skip-build") == true)
        #expect(!FileManager.default.fileExists(atPath: rig.record.deletingLastPathComponent().appending(path: "gui-bundle").path))
    }

    /// Each way the record stops holding makes the suite build again and say why: a commit since, a changed file, a
    /// build in the folder since.
    @Test(arguments: Breakage.allCases)
    func aRecordThatNoLongerHoldsBuildsAgainAndSaysWhy(_ breakage: Breakage) async throws {
        // Arrange
        let rig = try await Rig.make()
        defer { rig.remove() }
        _ = try await rig.prebuild()
        try await rig.break(breakage)
        let buildsBefore = try rig.builds().count

        // Act
        let run = try await rig.suite("unit", "--prebuilt")

        // Assert
        #expect(run.status == 0, "\(run.standardError)")
        #expect(try rig.builds().count > buildsBefore)
        #expect(run.standardError.contains("--prebuilt: the record does not hold (\(breakage.reason)"), "\(run.standardError)")
    }

    /// --prebuilt-only refuses to build when the record does not hold, and starts no test.
    @Test func prebuiltOnlyFailsInsteadOfBuilding() async throws {
        // Arrange
        let rig = try await Rig.make()
        defer { rig.remove() }
        _ = try await rig.prebuild()
        try await rig.break(.buildSince)
        let buildsBefore = try rig.builds().count

        // Act
        let run = try await rig.suite("unit", "--prebuilt-only")

        // Assert
        #expect(run.status != 0)
        #expect(run.standardError.contains("--prebuilt-only: the record does not hold"), "\(run.standardError)")
        #expect(try rig.builds().count == buildsBefore)
        #expect(try rig.tests().isEmpty)
    }

    /// Without a record, --prebuilt builds as a run without it does.
    @Test func noRecordBuildsAsWithoutTheOption() async throws {
        // Arrange
        let rig = try await Rig.make()
        defer { rig.remove() }

        // Act
        let run = try await rig.suite("unit", "--prebuilt")

        // Assert
        #expect(run.status == 0, "\(run.standardError)")
        #expect(try rig.builds().count == 1)
        #expect(run.standardError.contains("--prebuilt: the record does not hold (no record of a whole-package build"), "\(run.standardError)")
    }

    /// The prebuild refuses a tree that differs from HEAD, and a build or an assembly that fails leaves no record, so
    /// no suite can trust a build that was not made whole from the recorded tree.
    @Test(arguments: PrebuildFailure.allCases)
    func aFailedPrebuildLeavesNoRecord(_ failure: PrebuildFailure) async throws {
        // Arrange
        let rig = try await Rig.make()
        defer { rig.remove() }
        _ = try await rig.prebuild()
        var environment: [String: String] = [:]
        switch failure {
        case .dirtyTree: try "changed\n".write(to: rig.repository.appending(path: "notes.txt"), atomically: true, encoding: .utf8)
        case .buildFails: environment["FAKE_SWIFT_BUILD_STATUS"] = "1"
        }

        // Act
        let second = try await rig.prebuild(environment)

        // Assert
        #expect(second.status != 0)
        #expect(!FileManager.default.fileExists(atPath: rig.record.path(percentEncoded: false)))
    }

    /// A suite's report goes to FABRIC_TEST_REPORT_DIR when it is set, so suites side by side keep their own.
    @Test func reportGoesToTheFolderTheEnvironmentNames() async throws {
        // Arrange
        let rig = try await Rig.make()
        defer { rig.remove() }
        let folder = rig.repository.appending(path: "build/reports-unit", directoryHint: .isDirectory)

        // Act
        let run = try await rig.suite("unit", environment: ["FABRIC_TEST_REPORT_DIR": folder.path(percentEncoded: false)])

        // Assert
        #expect(run.status == 0, "\(run.standardError)")
        #expect(FileManager.default.fileExists(atPath: folder.appending(path: "test-report.md").path(percentEncoded: false)))
        #expect(!FileManager.default.fileExists(atPath: rig.repository.appending(path: "build/test-report.md").path(percentEncoded: false)))
    }

    enum Breakage: CaseIterable, Sendable {
        case commitSince, changedFile, buildSince

        var reason: String {
            switch self {
            case .commitSince: "HEAD's tree is"
            case .changedFile: "the working tree differs from HEAD"
            case .buildSince: "the build database changed since the recorded build"
            }
        }
    }

    enum PrebuildFailure: CaseIterable, Sendable {
        case dirtyTree, buildFails
    }

    /// A throwaway repository of the runner (``RunnerStandIns``) with a build folder, its stand-in build database and
    /// a log of the bundle assemblies.
    struct Rig {
        let standIns: RunnerStandIns
        let scratchPath: URL
        let database: URL
        let assemblyLog: URL

        var repository: URL { standIns.runner.deletingLastPathComponent().deletingLastPathComponent() }
        var record: URL { scratchPath.appending(path: "prebuilt/record") }

        static func make() async throws -> Rig {
            let standIns = try await RunnerStandIns.make()
            let repository = standIns.runner.deletingLastPathComponent().deletingLastPathComponent()
            let scratchPath = repository.appending(path: ".build/b", directoryHint: .isDirectory)
            return Rig(
                standIns: standIns, scratchPath: scratchPath,
                database: scratchPath.appending(path: "out/Intermediates.noindex/XCBuildData/build.db"),
                assemblyLog: standIns.scratch.appending(path: "assembly.log"))
        }

        func remove() { try? FileManager.default.removeItem(at: standIns.scratch) }

        private func environment(_ extra: [String: String]) -> [String: String] {
            standIns.environment
                .merging([
                    "FAKE_SWIFT_BUILD_DATABASE": database.path(percentEncoded: false),
                    "ASSEMBLY_LOG": assemblyLog.path(percentEncoded: false),
                ]) { _, new in new }
                .merging(extra) { _, new in new }
        }

        func prebuild(_ extra: [String: String] = [:], withBundle: Bool = false) async throws -> ProcessResult {
            let options = withBundle ? ["--with-bundle"] : []
            return try await Tooling.run(
                repository.appending(path: "scripts/prebuild.sh"),
                arguments: options + ["--scratch-path", scratchPath.path(percentEncoded: false)],
                environment: environment(extra), currentDirectory: repository)
        }

        func suite(_ name: String, _ options: String..., environment extra: [String: String] = [:]) async throws -> ProcessResult {
            try await Tooling.run(
                standIns.runner, arguments: [name] + options + ["--scratch-path", scratchPath.path(percentEncoded: false)],
                environment: environment(extra), currentDirectory: repository)
        }

        func `break`(_ breakage: Breakage) async throws {
            switch breakage {
            case .commitSince:
                try "more\n".write(to: repository.appending(path: "notes.txt"), atomically: true, encoding: .utf8)
                _ = try await standIns.git(["add", "notes.txt"])
                _ = try await standIns.git(["commit", "-q", "-m", "Another tree"])
            case .changedFile:
                try "changed\n".write(to: repository.appending(path: "notes.txt"), atomically: true, encoding: .utf8)
            case .buildSince:
                let handle = try FileHandle(forWritingTo: database)
                try handle.seekToEnd()
                try handle.write(contentsOf: Data("another build\n".utf8))
                try handle.close()
            }
        }

        /// The stand-in `swift build` calls, `--show-bin-path` left out (it builds nothing).
        func builds() throws -> [String] {
            try standIns.lines(of: standIns.swiftLog).filter { $0.hasPrefix("build ") && !$0.contains("--show-bin-path") }
        }

        func tests() throws -> [String] {
            try standIns.lines(of: standIns.swiftLog).filter { $0.hasPrefix("test ") }
        }

        func assemblies() throws -> [String] {
            FileManager.default.fileExists(atPath: assemblyLog.path(percentEncoded: false)) ? try standIns.lines(of: assemblyLog) : []
        }
    }
}
