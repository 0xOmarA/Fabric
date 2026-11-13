import FabricTestScratchTesting
import Foundation
import Testing

/// `scripts/test-target.sh --configuration release` builds and runs a target optimised, as the app ships, so a report
/// such as the first-sync report measures release code: every `swift build` of the script, the bin path the bundles
/// run from included, takes the chosen configuration, and a configuration SwiftPM does not have is refused before
/// anything builds.
@Suite(.scratchDirectory)
struct TestTargetConfigurationTests {
    /// Every `swift build` command line of the script passes the configuration, so a release run never builds a
    /// target in release and runs a debug bundle, or the reverse.
    @Test func everyBuildOfTheScriptTakesTheConfiguration() throws {
        // Arrange
        let text = try String(contentsOf: Tooling.script("test-target.sh"), encoding: .utf8)

        // Act
        let builds = text.split(separator: "\n").filter { line in
            let code = line.trimmingCharacters(in: .whitespaces)
            return !code.hasPrefix("#") && code.contains("swift build ")
        }

        // Assert
        #expect(builds.count == 3)
        #expect(builds.allSatisfy { $0.contains(#"${CONFIGURATION[@]+"${CONFIGURATION[@]}"}"#) })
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
