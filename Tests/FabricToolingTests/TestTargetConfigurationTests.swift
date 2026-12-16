import FabricTestScratchTesting
import Foundation
import Testing

/// `scripts/test-target.sh --configuration release` builds and runs a target optimised, as the app ships, so a report
/// such as the first-sync report measures release code: every `swift build` of the script, the bin path the bundles
/// run from included, takes the chosen configuration, and a configuration SwiftPM does not have is refused before
/// anything builds.
@Suite(.scratchDirectory)
struct TestTargetConfigurationTests {
    /// The stand-in compiler leaves no symlink or bundle. The runner must query the release bin path
    /// after building both the test target and its host, then stop before running any test.
    @Test func everyBuildOfTheScriptTakesTheConfiguration() async throws {
        // Arrange
        let repository = try await RunnerStandIns.make()
        let scratch = repository.scratch.appending(path: "release build").path(percentEncoded: false)

        // Act
        let result = try await Tooling.run(
            Tooling.script("test-target.sh"),
            arguments: ["FabricInteropTests", "--scratch-path", scratch, "--configuration", "release"],
            environment: repository.environment)
        let builds = try repository.lines(of: repository.swiftLog)

        // Assert
        #expect(result.status == 1)
        #expect(result.standardError.contains("no test bundle"))
        #expect(builds.count == 3)
        #expect(builds.allSatisfy { $0.contains("--configuration release") && $0.contains("--scratch-path \(scratch)") })
        #expect(builds.contains { $0.contains("--show-bin-path") })
    }

    /// A configuration other than debug or release, or none after the option, is a usage error that names the
    /// choices, before any build starts.
    @Test(arguments: [["--configuration", "fast"], ["--configuration"]])
    func anUnknownConfigurationIsRefusedBeforeAnyBuild(arguments: [String]) async throws {
        // Arrange
        let script = Tooling.script("test-target.sh")

        // Act
        let result = try await Tooling.run(script, arguments: ["FabricCoreTests"] + arguments)

        // Assert
        #expect(result.status == 1)
        #expect(result.standardError.contains("debug or release"))
        #expect(!result.standardError.contains("swift build"))
    }
}
