import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing

/// Message search is reached only through the seam (`docs/research/search-spec-proposal.md#the-search-engine-contract`): an account's
/// `AccountMessageSearch`, from the process's `MessageSearchEngines`, made once at launch from the switch. The walk finds
/// with `grep` every line under `Sources` that breaks one of these rules, outside a comment, and reports it by file and
/// line:
///
/// - today's engine (`SearchSession(`, `SearchRepository(`) is built only by itself (`Sources/FabricSearch/Query`) and
///   by the seam (`Sources/FabricSearch/Seam`); server search (`ServerSearchSession`, DC 14.9) is the lease's own path
///   and not an engine;
/// - the search file's reader (`SearchFileReader(`, `SearchFileReader<`) only by the engine and its wiring;
/// - the engines (`MessageSearchEngines(`) only by the seam and the three places a process's launch builds them;
/// - the switch's variable is read only by the seam and the launch options, and forwarded only to the agent's job.
///
/// A window, a model, the runtime or a tool that built an engine of its own would answer with an engine the switch
/// did not choose, beside the one the rest of the app asks.
@Suite(.scratchDirectory)
struct SearchSeamGuardTests {
    /// One rule: what a breaking line contains, and the files and folders where it is allowed.
    struct Rule: Sendable {
        /// What the rule guards, for the report.
        let name: String
        /// What a breaking line contains, as `grep -E` reads it.
        let pattern: String
        /// Paths under the repository where the line is allowed: a folder ends with `/`.
        let allowed: [String]
    }

    /// The rules.
    static let rules = [
        Rule(name: "builds today's engine", pattern: #"(^|[^A-Za-z0-9_])(SearchSession|SearchRepository)\("#, allowed: ["Sources/FabricSearch/Query/", "Sources/FabricSearch/Seam/"]),
        Rule(
            name: "builds the search file's reader", pattern: #"(^|[^A-Za-z0-9_])SearchFileReader[(<]"#,
            allowed: ["Sources/FabricSearchEngine/", "Sources/FabricSearch/Reader/", "Sources/FabricSearchWiring/"]),
        Rule(
            name: "builds message search engines", pattern: #"(^|[^A-Za-z0-9_])MessageSearchEngines\("#,
            allowed: [
                "Sources/FabricSearch/Seam/", "Sources/FabricRuntime/Process/RuntimeEnvironment.swift", "Sources/FabricAppRole/Composition/AppSystem.swift",
                "Sources/FabricAgentRole/AgentRuntimes.swift",
            ]),
        Rule(
            name: "reads the search switch", pattern: #"SearchEngineChoice\.variable|FABRIC_SUITE_SEARCH_ENGINE|SearchEngineChoice\(suiteValue:"#,
            allowed: [
                "Sources/FabricSearch/Seam/SearchEngineChoice.swift", "Sources/FabricAppRole/Launch/AppLaunchOptions.swift",
                "Sources/FabricAgentRole/AgentLaunchOptions.swift", "Sources/FabricPlatform/Registration/LaunchdJobRegistration.swift",
            ]),
    ]

    /// Every line under `root/Sources` that breaks a rule, as `path:line: rule`.
    static func breaches(under root: URL) async throws -> [String] {
        var found: [String] = []
        for rule in rules {
            let result = try await Tooling.run(
                URL(filePath: "/usr/bin/grep"), arguments: ["-rnE", "--include=*.swift", rule.pattern, "Sources"], currentDirectory: root)
            guard result.status <= 1 else {
                throw ToolingError.scratchSetupFailed("grep: \(result.standardError)")
            }
            let pattern = try Regex(rule.pattern)
            for line in result.standardOutput.split(separator: "\n") {
                let parts = line.split(separator: ":", maxSplits: 2, omittingEmptySubsequences: false)
                guard parts.count == 3 else {
                    continue
                }
                let path = String(parts[0])
                let code = parts[2].components(separatedBy: "//").first ?? ""
                guard code.contains(pattern), !rule.allowed.contains(where: { $0.hasSuffix("/") ? path.hasPrefix($0) : path == $0 }) else {
                    continue
                }
                found.append("\(path):\(parts[1]): \(rule.name)")
            }
        }
        return found
    }

    /// No source reaches an engine but through the seam, and each allowed place still holds what its rule finds, so the
    /// walk reads the sources it means to.
    @Test func noSourceReachesAnEngineButThroughTheSeam() async throws {
        // Arrange
        let root = Tooling.repositoryRoot
        func read(_ path: String) throws -> String {
            try String(contentsOf: root.appending(path: path), encoding: .utf8)
        }

        // Act
        let found = try await Self.breaches(under: root)

        // Assert
        #expect(found == [], "\(found.joined(separator: "\n"))")
        #expect(try read("Sources/FabricSearch/Seam/MessageSearchEngines.swift").contains("SearchSession(readers: parts.readers"))
        #expect(try read("Sources/FabricAppRole/Composition/AppSystem.swift").contains("MessageSearchEngines(choice: options.searchEngine)"))
        #expect(try read("Sources/FabricAppRole/Launch/AppLaunchOptions.swift").contains("SearchEngineChoice(suiteValue: environment[SearchEngineChoice.variable])"))
    }

    /// A window, a model, the runtime and a tool that each build an engine, or read the switch themselves, are reported
    /// by file and line; the same names in a comment, and in the places each rule allows, are not.
    @Test func plantedWaysAroundTheSeamAreReportedByFileAndLine() async throws {
        // Arrange
        let root = try TestScratch.newFolder(named: "seam")
        let files = [
            "Sources/FabricUI/Search/Planted.swift": """
                let session = SearchSession(readers: readers, damage: sink)
                // SearchSession(readers:) in a comment is no engine
                let server = ServerSearchSession(readers: readers, source: source, plaintext: plaintext)
                let engines = MessageSearchEngines(choice: .searchFile)
                """,
            "Sources/FabricPresentation/Search/Planted.swift": """
                let reader = SearchFileReader(store: snapshot, authority: store, clock: clock)
                let typed = SearchFileReader<Store, Authority>.self
                """,
            "Sources/FabricRuntime/Account/Planted.swift": """
                let repository = SearchRepository(pageSize: 30)
                let choice = SearchEngineChoice(suiteValue: ProcessInfo.processInfo.environment[SearchEngineChoice.variable])
                """,
            "Sources/FabricAgentAccess/Search/Planted.swift": """
                let raw = ProcessInfo.processInfo.environment["FABRIC_SUITE_SEARCH_ENGINE"]
                """,
            "Sources/FabricSearch/Query/SearchSession.swift": "let session = SearchSession(readers: readers, damage: damage)\n",
            "Sources/FabricSearch/Seam/MessageSearchEngines.swift": "let session = SearchSession(readers: parts.readers, damage: parts.damage)\n",
            "Sources/FabricSearchEngine/Reader/Planted.swift": "let reader = SearchFileReader(store: snapshot, authority: store, clock: clock)\n",
            "Sources/FabricAppRole/Composition/AppSystem.swift": "system.search = MessageSearchEngines(choice: options.searchEngine)\n",
            "Sources/FabricAppRole/Launch/AppLaunchOptions.swift": "let choice = SearchEngineChoice(suiteValue: environment[SearchEngineChoice.variable])\n",
        ]
        for (path, text) in files {
            let file = root.appending(path: path)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try text.write(to: file, atomically: true, encoding: .utf8)
        }

        // Act
        let found = try await Self.breaches(under: root)

        // Assert
        #expect(
            found.sorted() == [
                "Sources/FabricAgentAccess/Search/Planted.swift:1: reads the search switch",
                "Sources/FabricPresentation/Search/Planted.swift:1: builds the search file's reader",
                "Sources/FabricPresentation/Search/Planted.swift:2: builds the search file's reader",
                "Sources/FabricRuntime/Account/Planted.swift:1: builds today's engine",
                "Sources/FabricRuntime/Account/Planted.swift:2: reads the search switch",
                "Sources/FabricUI/Search/Planted.swift:1: builds today's engine",
                "Sources/FabricUI/Search/Planted.swift:4: builds message search engines",
            ], "\(found.joined(separator: "\n"))")
    }
}
