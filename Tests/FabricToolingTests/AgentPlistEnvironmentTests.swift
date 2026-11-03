import FabricTestScratchTesting
import Foundation
import Testing

/// The launch-agent plist starts the agent role in the system allocator's space-efficient mode (PN 1.15, F-PN33):
/// the checked-in template carries `MallocSpaceEfficient=1` in `EnvironmentVariables`, and `scripts/bundle.sh` keeps
/// it in every plist it renders and refuses one that lost it.
@Suite(.scratchDirectory)
struct AgentPlistEnvironmentTests {
    /// The template's `EnvironmentVariables` are exactly `MallocSpaceEfficient=1`, and the plist `bundle.sh
    /// agent-plist` renders for the development channel carries the same dictionary.
    @Test func renderedAgentPlistStartsTheAgentInTheSpaceEfficientAllocatorMode() async throws {
        // Arrange
        let output = try Tooling.makeScratchDirectory().appending(path: "agent.plist")
        let template = Tooling.repositoryRoot.appending(path: "Packaging/agent.plist.template")

        // Act
        let render = try await Tooling.run(Tooling.script("bundle.sh"), arguments: ["agent-plist", "--output", output.path(percentEncoded: false)])
        let templateEnvironment = try Self.environment(of: template)
        let renderedEnvironment = try Self.environment(of: output)

        // Assert
        #expect(render.status == 0, "\(render.standardError)")
        #expect(templateEnvironment == ["MallocSpaceEfficient": "1"])
        #expect(renderedEnvironment == templateEnvironment)
    }

    /// `bundle.sh`'s check of a rendered plist, run on a copy of the template whose `EnvironmentVariables` were
    /// removed, fails naming the key, so no bundle can ship an agent in the allocator's default mode.
    @Test func plistCheckRefusesAnAgentPlistWithoutTheTemplatesEnvironment() async throws {
        // Arrange
        let scratch = try Tooling.makeScratchDirectory()
        let stripped = scratch.appending(path: "stripped.plist")
        let rendered = try await Tooling.run(Tooling.script("bundle.sh"), arguments: ["agent-plist", "--output", stripped.path(percentEncoded: false)])
        let removal = try await Tooling.run(URL(filePath: "/usr/bin/plutil"), arguments: ["-remove", "EnvironmentVariables", stripped.path(percentEncoded: false)])
        let check = try Self.checkScript(in: scratch)

        // Act
        let result = try await Tooling.run(URL(filePath: "/bin/bash"), arguments: [check.path(percentEncoded: false), stripped.path(percentEncoded: false)])

        // Assert
        #expect(rendered.status == 0)
        #expect(removal.status == 0)
        #expect(result.status == 1)
        #expect(result.standardError.contains("has no EnvironmentVariables"), "\(result.standardError)")
    }

    /// The `EnvironmentVariables` dictionary of the plist at `url`.
    private static func environment(of url: URL) throws -> [String: String] {
        try PropertyListDecoder().decode(LaunchJobEnvironment.self, from: try Data(contentsOf: url)).variables
    }

    /// A script in `folder` that runs `bundle.sh`'s own `check_agent_plist` (extracted from the script, so the test
    /// checks the function the bundle steps call) on its first argument against the checked-in template.
    private static func checkScript(in folder: URL) throws -> URL {
        let bundle = try String(contentsOf: Tooling.script("bundle.sh"), encoding: .utf8)
        let lines = bundle.components(separatedBy: "\n")
        let start = try #require(lines.firstIndex(of: "check_agent_plist() {"))
        let end = try #require(lines[start...].firstIndex(of: "}"))
        let template = Tooling.repositoryRoot.appending(path: "Packaging/agent.plist.template").path(percentEncoded: false)
        let script = (["fail() { echo \"bundle.sh: $*\" >&2; exit 1; }", "TEMPLATE='\(template)'"] + lines[start...end] + ["check_agent_plist \"$1\""])
            .joined(separator: "\n")
        let url = folder.appending(path: "check.sh")
        try script.write(to: url, atomically: true, encoding: .utf8)
        return url
    }
}

/// The part of a launchd job plist these tests read.
private struct LaunchJobEnvironment: Decodable {
    /// `EnvironmentVariables`.
    let variables: [String: String]

    /// The plist key.
    private enum CodingKeys: String, CodingKey {
        /// `EnvironmentVariables`.
        case variables = "EnvironmentVariables"
    }
}
