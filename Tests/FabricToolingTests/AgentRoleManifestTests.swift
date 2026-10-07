import FabricTestScratchTesting
import Foundation
import Testing

/// The agent role of the one executable reaches no app-only code (backbone G3, G8; PN 1.2.5): checked on the manifest's
/// evaluated target graph and on the dispatch file itself.
@Suite(.scratchDirectory)
struct AgentRoleManifestTests {
    /// The targets the agent role's closure must never contain (backbone G3).
    private static let appOnly: Set<String> = [
        "FabricPresentation", "FabricUI", "FabricTextLayout", "FabricMedia", "FabricCallMedia", "WebRTC", "FabricAppRole",
        "FabricTestHarness", "FabricTestDoubles", "FabricTestScratch", "FabricTestScratchTesting",
    ]

    /// G3 on the evaluated manifest: the transitive closure of `FabricAgentRole` holds the runtime and the platform
    /// adapters and none of the UI, media, WebRTC, app-role or test-support targets.
    @Test func agentRoleClosureExcludesAppOnlyTargets() throws {
        // Arrange
        let graph = try Self.evaluatedGraph()

        // Act
        let closure = Self.closure(of: "FabricAgentRole", in: graph)

        // Assert
        #expect(closure.contains("FabricRuntime"))
        #expect(closure.contains("FabricPlatform"))
        #expect(closure.isDisjoint(with: Self.appOnly))
        #expect(Self.closure(of: "FabricAppRole", in: graph).contains("FabricUI"))
    }

    /// L15 on the checked-in repository: `Sources/Fabric/` passes the rule, and the dispatch file names nothing but
    /// the two role libraries, `LaunchRole`, the command line and the two role entry points.
    @Test func dispatcherReferencesOnlyRoleEntryPoints() throws {
        // Arrange
        let dispatch = try String(contentsOf: Tooling.repositoryRoot.appending(path: "Sources/Fabric/main.swift"), encoding: .utf8)

        // Act
        let lint = try Tooling.run(Tooling.script("lint.sh"), arguments: ["--root", Tooling.repositoryRoot.path(), "--rules", "L15"])
        let names = Self.capitalisedNames(in: dispatch)

        // Assert
        #expect(lint.status == 0)
        #expect(!lint.standardOutput.contains("L15"))
        #expect(names == ["AgentRole", "AppRole", "CommandLine", "FabricAgentRole", "FabricAppRole", "LaunchRole"])
        #expect(dispatch.contains("case .agent: AgentRole.run()"))
        #expect(dispatch.contains("case .app: AppRole.run()"))
    }

    /// Every target's direct dependencies from `swift package dump-package` of the checked-in manifest, evaluated alone
    /// in a scratch folder.
    private static func evaluatedGraph() throws -> [String: [String]] {
        let scratch = try Tooling.makeScratchDirectory()
        let manifest = try String(contentsOf: Tooling.repositoryRoot.appending(path: "Package.swift"), encoding: .utf8)
        try manifest.write(to: scratch.appending(path: "Package.swift"), atomically: true, encoding: .utf8)
        let result = try Tooling.run(URL(filePath: "/usr/bin/env"), arguments: ["swift", "package", "--package-path", scratch.path(), "dump-package"])
        let package = try JSONDecoder().decode(DumpedPackage.self, from: Data(result.standardOutput.utf8))
        return Dictionary(uniqueKeysWithValues: package.targets.map { ($0.name, $0.dependencies.flatMap(\.names)) })
    }

    /// Every target reachable from `root`, `root` included.
    private static func closure(of root: String, in graph: [String: [String]]) -> Set<String> {
        var seen: Set<String> = []
        var stack = [root]
        while let next = stack.popLast() {
            guard seen.insert(next).inserted else {
                continue
            }
            stack.append(contentsOf: graph[next] ?? [])
        }
        return seen
    }

    /// The capitalised identifiers of `source`, sorted and unique.
    private static func capitalisedNames(in source: String) -> [String] {
        let words = source.split { !($0.isLetter || $0.isNumber) }
        return Array(Set(words.filter { $0.first?.isUppercase ?? false }.map(String.init))).sorted()
    }
}

/// The part of `dump-package`'s output the graph needs.
private struct DumpedPackage: Decodable {
    /// The targets.
    let targets: [DumpedTarget]
}

/// One target of `dump-package`.
private struct DumpedTarget: Decodable {
    /// Its name.
    let name: String
    /// Its dependencies.
    let dependencies: [DumpedDependency]
}

/// One dependency entry, `{"target": [name, condition]}` or `{"byName": [name, condition]}`.
private struct DumpedDependency: Decodable {
    /// The names it lists.
    let names: [String]

    /// Decodes the string elements of whichever keyed array the entry holds.
    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: AnyKey.self)
        names = try container.allKeys.flatMap { key in
            try container.decode([NameElement].self, forKey: key).compactMap(\.name)
        }
    }
}

/// Any key of a JSON object.
private struct AnyKey: CodingKey {
    /// The key's text.
    let stringValue: String
    /// No integer keys.
    let intValue: Int? = nil

    /// A key of `stringValue`.
    init(stringValue: String) {
        self.stringValue = stringValue
    }

    /// Integer keys are not used.
    init?(intValue: Int) {
        nil
    }
}

/// One element of a dependency's array: the target's name, or a condition that is not a name.
private struct NameElement: Decodable {
    /// The name, when the element is a string.
    let name: String?

    /// Reads a string element; any other element has no name.
    init(from decoder: any Decoder) throws {
        name = try? decoder.singleValueContainer().decode(String.self)
    }
}
