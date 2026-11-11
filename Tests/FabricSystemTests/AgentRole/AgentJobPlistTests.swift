import FabricCore
import FabricNotify
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing

/// The launchd job the `gui` suites load for the bundled agent (`AgentJob`): launchd starts the agent with none of the
/// run's environment, so the plist the rig renders carries the run's window-screen request in `EnvironmentVariables`
/// (the agent passes it on to the UI roles it launches, whose windows then open on the built-in display) beside the
/// scratch root and the Keychain run, and carries nothing of the run's request when the run made none.
/// Rendering writes a file and loads nothing into launchd.
@Suite(.scratchDirectory)
struct AgentJobPlistTests {
    /// A bundle that is never assembled: rendering the job only names its executable.
    static let bundle = GuiAgentBundle(
        app: URL(filePath: "/Applications/Fabric Job Test.app", directoryHint: .isDirectory), build: BuildStamp(bytes: [1, 2, 3]))

    /// A run with `FABRIC_WINDOW_SCREEN=builtin` renders it, and only it of the run's environment, into the job's
    /// variables.
    @Test func renderedJobCarriesTheRunsWindowScreenRequest() throws {
        // Arrange
        let root = try TestScratch.newFolder(named: "agent-job-root")
        let run = ["FABRIC_WINDOW_SCREEN": "builtin", "HOME": "/Users/someone", "PATH": "/usr/bin"]

        // Act
        let job = try AgentJob(bundle: Self.bundle, root: root, keychainRun: "host", keepAlive: false, run: run)
        let variables = try Self.variables(of: job.plist)

        // Assert
        #expect(variables["FABRIC_WINDOW_SCREEN"] == "builtin")
        #expect(variables["FABRIC_DATA_ROOT"] == root.path(percentEncoded: false))
        #expect(variables["FABRIC_KEYCHAIN_RUN"] == "host")
        #expect(variables["HOME"] == nil && variables["PATH"] == nil)
    }

    /// A run without the request renders no window-screen variable.
    @Test func renderedJobOfARunWithoutTheRequestCarriesNone() throws {
        // Arrange
        let root = try TestScratch.newFolder(named: "agent-job-root")

        // Act
        let job = try AgentJob(bundle: Self.bundle, root: root, keychainRun: "host", keepAlive: false, run: ["HOME": "/Users/someone"])
        let variables = try Self.variables(of: job.plist)

        // Assert
        #expect(variables["FABRIC_WINDOW_SCREEN"] == nil)
        #expect(variables["FABRIC_KEYCHAIN_RUN"] == "host")
    }

    /// The `EnvironmentVariables` of the plist at `url`.
    private static func variables(of url: URL) throws -> [String: String] {
        try PropertyListDecoder().decode(JobVariables.self, from: try Data(contentsOf: url)).variables
    }
}

/// The part of a launchd job plist these tests read.
private struct JobVariables: Decodable {
    /// `EnvironmentVariables`.
    let variables: [String: String]

    /// The plist key.
    private enum CodingKeys: String, CodingKey {
        /// `EnvironmentVariables`.
        case variables = "EnvironmentVariables"
    }
}
