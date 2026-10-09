import FabricTestHarness
import Foundation

/// The environment launchd starts the agent role with: `EnvironmentVariables` of the checked-in launch-agent plist
/// template, which runs the agent in the system allocator's space-efficient mode (PN 1.15, F-PN33).
///
/// A host a system test starts in the agent role, and the launchd job the `gui` suite renders for the bundled agent,
/// get exactly these variables, read from the template itself, so a footprint they measure is the footprint of the
/// agent as it ships (BB-A22, PN-S28b, PN-S28c) and the two can never drift apart.
///
/// ```swift
/// let variables = try AgentLaunchEnvironment.variables()   // ["MallocSpaceEfficient": "1"]
/// ```
enum AgentLaunchEnvironment {
    /// The template's `EnvironmentVariables` in the repository at `root`; throws when the template cannot be read or
    /// holds no string dictionary under that key.
    static func variables(repository root: URL = HarnessEnvironment.current.repositoryRoot) throws(HarnessFailure) -> [String: String] {
        let template = root.appending(path: "Packaging/agent.plist.template")
        let data: Data
        do {
            data = try Data(contentsOf: template)
        } catch {
            throw .fileSystem(operation: "read", path: template.path(percentEncoded: false), reason: error.localizedDescription)
        }
        do {
            return try PropertyListDecoder().decode(TemplateEnvironment.self, from: data).variables
        } catch {
            throw .malformed(what: template.lastPathComponent, reason: "no EnvironmentVariables dictionary of strings: \(error)")
        }
    }
}

/// The part of the launch-agent plist template `AgentLaunchEnvironment` reads.
private struct TemplateEnvironment: Decodable {
    /// `EnvironmentVariables`.
    let variables: [String: String]

    /// The plist key.
    private enum CodingKeys: String, CodingKey {
        /// `EnvironmentVariables`.
        case variables = "EnvironmentVariables"
    }
}
