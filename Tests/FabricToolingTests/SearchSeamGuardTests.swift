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
/// - the search file's engines (`SearchFileEngines(`) only by the wiring and the two roles, which hand them to the
///   seam with the switch's choice;
/// - the switch's variable is read only by the seam and the launch options, and forwarded only to the agent's job;
/// - the search file is opened or created only by the account owner's `OwnerParts.openSearchFile`, behind the switch
///   (the store author's guard), so no other path writes a file while production ships today's engine.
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
        /// Where the rule applies, folders ending with `/`; nil for everywhere under `Sources`.
        var only: [String]? = nil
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
            name: "builds the search file's engines", pattern: #"(^|[^A-Za-z0-9_])SearchFileEngines\("#,
            allowed: ["Sources/FabricSearchWiring/", "Sources/FabricAppRole/Composition/AppSystem.swift", "Sources/FabricAgentRole/AgentRuntimes.swift"]),
        Rule(
            name: "reads the search switch", pattern: #"SearchEngineChoice\.variable|FABRIC_SUITE_SEARCH_ENGINE|SearchEngineChoice\(suiteValue:"#,
            allowed: [
                "Sources/FabricSearch/Seam/SearchEngineChoice.swift", "Sources/FabricAppRole/Launch/AppLaunchOptions.swift",
                "Sources/FabricAgentRole/AgentLaunchOptions.swift", "Sources/FabricPlatform/Registration/LaunchdJobRegistration.swift",
            ]),
        Rule(
            name: "opens the search file", pattern: #"(^|[^A-Za-z0-9_])SearchFileOpening\.open\("#,
            allowed: ["Sources/FabricRuntime/Account/OwnerParts.swift", "Sources/FabricSearch/SearchFile/", "Sources/FabricSearch/Engine/", "Sources/FabricSearchEngine/"]),
        Rule(
            name: "names the answering engine to the person", pattern: #"answeredBy"#, allowed: [],
            only: ["Sources/FabricPresentation/", "Sources/FabricUI/"]),
        Rule(
            name: "names the answering engine to the person", pattern: #"SearchEngineChoice"#,
            allowed: ["Sources/FabricUI/Forms/Settings/SettingsPreferences.swift"],
            only: ["Sources/FabricPresentation/", "Sources/FabricUI/"]),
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
                let applies = rule.only.map { $0.contains(where: { path.hasPrefix($0) }) } ?? true
                guard applies, code.contains(pattern), !rule.allowed.contains(where: { $0.hasSuffix("/") ? path.hasPrefix($0) : path == $0 }) else {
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
        #expect(try read("Sources/FabricAppRole/Composition/AppSystem.swift").contains(
            "MessageSearchEngines(choice: options.searchEngine, searchFile: SearchFileEngines(now:"))
        #expect(try read("Sources/FabricAgentRole/AgentRuntimes.swift").contains(
            "MessageSearchEngines(choice: parts.options.searchEngine, searchFile: SearchFileEngines(now:"))
        #expect(try read("Sources/FabricAppRole/Launch/AppLaunchOptions.swift").contains("SearchEngineChoice(suiteValue: environment[SearchEngineChoice.variable])"))
    }

    /// No text Fabric shows names an engine or tells the person which one answered (the lead's third condition of
    /// 2026-11-17): no line of the strings under `Localization` says "engine", "old index", "new index" or "search index".
    @Test func noShownTextNamesAnEngine() throws {
        // Arrange
        let folder = Tooling.repositoryRoot.appending(path: "Localization")
        let files = ["en.strings", "en.stringsdict"].map { folder.appending(path: $0) }
        let naming = try Regex(#"(?i)\bengines?\b|\b(old|new|search) index\b"#)

        // Act
        var found: [String] = []
        for file in files {
            let text = try String(contentsOf: file, encoding: .utf8)
            for (number, line) in text.split(separator: "\n", omittingEmptySubsequences: false).enumerated()
            where !line.hasPrefix("/*") && line.contains(naming) {
                found.append("\(file.lastPathComponent):\(number + 1): \(line)")
            }
        }

        // Assert
        #expect(found == [], "\(found.joined(separator: "\n"))")
        #expect(files.allSatisfy { FileManager.default.fileExists(atPath: $0.path(percentEncoded: false)) })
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
                let file = SearchFileEngines(now: { 0 })
                """,
            "Sources/FabricAgentAccess/Search/Planted.swift": """
                let raw = ProcessInfo.processInfo.environment["FABRIC_SUITE_SEARCH_ENGINE"]
                let file = try await SearchFileOpening.open(paths: paths, state: state, connect: connect)
                let engine = answer.answeredBy
                """,
            "Sources/FabricPresentation/Search/NamedEngine.swift": """
                let label = answer.answeredBy == .searchFile ? "New search" : ""
                // answeredBy in a comment names nothing
                let now: SearchEngineChoice = await search.answering(.account, visible: .everything)
                """,
            "Sources/FabricUI/Forms/Settings/SettingsPreferences.swift": """
                var preferred: SearchEngineChoice
                let label = answer.answeredBy
                """,
            "Sources/FabricSearch/Query/SearchSession.swift": "let session = SearchSession(readers: readers, damage: damage)\n",
            "Sources/FabricSearch/Seam/MessageSearchEngines.swift": "let session = SearchSession(readers: parts.readers, damage: parts.damage)\n",
            "Sources/FabricSearchEngine/Reader/Planted.swift": "let reader = SearchFileReader(store: snapshot, authority: store, clock: clock)\n",
            "Sources/FabricAppRole/Composition/AppSystem.swift":
                "system.search = MessageSearchEngines(choice: options.searchEngine, searchFile: SearchFileEngines(now: { mac.now().milliseconds }))\n",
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
                "Sources/FabricAgentAccess/Search/Planted.swift:2: opens the search file",
                "Sources/FabricPresentation/Search/NamedEngine.swift:1: names the answering engine to the person",
                "Sources/FabricPresentation/Search/NamedEngine.swift:3: names the answering engine to the person",
                "Sources/FabricPresentation/Search/Planted.swift:1: builds the search file's reader",
                "Sources/FabricPresentation/Search/Planted.swift:2: builds the search file's reader",
                "Sources/FabricRuntime/Account/Planted.swift:1: builds today's engine",
                "Sources/FabricRuntime/Account/Planted.swift:2: reads the search switch",
                "Sources/FabricRuntime/Account/Planted.swift:3: builds the search file's engines",
                "Sources/FabricUI/Forms/Settings/SettingsPreferences.swift:2: names the answering engine to the person",
                "Sources/FabricUI/Search/Planted.swift:1: builds today's engine",
                "Sources/FabricUI/Search/Planted.swift:4: builds message search engines",
            ], "\(found.joined(separator: "\n"))")
    }
}
