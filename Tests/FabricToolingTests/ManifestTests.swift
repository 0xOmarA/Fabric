import FabricTestScratchTesting
import Foundation
import Testing

/// A scratch edit of `Package.swift` that must make manifest evaluation fail.
struct ManifestViolation: Sendable, CustomTestStringConvertible {
    /// What the edit does.
    let name: String
    /// Text of the checked-in manifest that is replaced.
    let original: String
    /// Replacement text.
    let replacement: String
    /// Fragment the evaluation error must contain.
    let expectedMessage: String

    /// The name shown in the test report.
    var testDescription: String { name }

    /// The manifest edits of BB-A20 and the further graph rules the manifest enforces.
    static let all: [ManifestViolation] = [
        ManifestViolation(
            name: "upward edge from FabricCore to FabricProtocol",
            original: #"Node(name: "FabricCore", level: 1, kind: .library, deps: ["FabricJSON", "FabricCrashFile"])"#,
            replacement: #"Node(name: "FabricCore", level: 1, kind: .library, deps: ["FabricJSON", "FabricCrashFile", "FabricProtocol"])"#,
            expectedMessage: "layering violation: FabricCore -> FabricProtocol"),
        ManifestViolation(
            name: "FabricUI added to FabricAgentRole",
            original: agentRoleDeps,
            replacement: agentRoleDeps + #""FabricUI", "#,
            expectedMessage: "layering violation: FabricAgentRole -> FabricUI"),
        ManifestViolation(
            name: "FabricPresentation added to FabricAgentRole",
            original: agentRoleDeps,
            replacement: agentRoleDeps + #""FabricPresentation", "#,
            expectedMessage: "agent role reaches app-only code"),
        ManifestViolation(
            name: "third dependency on the Fabric executable",
            original: #"deps: ["FabricAppRole", "FabricAgentRole"]),"#,
            replacement: #"deps: ["FabricAppRole", "FabricAgentRole", "FabricUI"]),"#,
            expectedMessage: "the executable only dispatches roles"),
        ManifestViolation(
            name: "test support reachable from the Fabric executable",
            original: #"Node(name: "FabricAppRole", level: 10, kind: .mainActorLibrary, deps: ["FabricUI", "FabricPresentation", "FabricPlatform", "FabricRuntime", "FabricAccount", "FabricAPI", "FabricCallMedia", "FabricE2EE", "FabricNet", "FabricNotify", "FabricRichText", "FabricStore", "FabricStrings", "FabricSync", "FabricTextLayout", "FabricVoIP", "FabricWork", "FabricSearch", "FabricSearchWiring", "FabricProtocol", "FabricMedia"])"#,
            replacement:
                #"Node(name: "FabricAppRole", level: 10, kind: .mainActorLibrary, deps: ["FabricUI", "FabricPresentation", "FabricPlatform", "FabricRuntime", "FabricTestDoubles"])"#,
            expectedMessage: "bundled executable links test support"),
        ManifestViolation(
            name: "FabricE2EE added back to FabricSearch",
            original: #"Node(name: "FabricSearch", level: 5, kind: .library, deps: ["#,
            replacement: #"Node(name: "FabricSearch", level: 5, kind: .library, deps: ["FabricE2EE", "#,
            expectedMessage: "FabricSearch must not reach FabricE2EE"),
    ]

    /// G9: no module below the window reaches FabricStrings, whose every new string would rebuild it, directly or
    /// through a module it depends on; FabricHostKit, which reaches it through FabricUI, never depends on it directly.
    static let offTheWindowStrings: [ManifestViolation] = [
        ManifestViolation(
            name: "FabricStrings added to FabricPresentation",
            original: #"Node(name: "FabricPresentation", level: 8, kind: .mainActorLibrary, deps: ["#,
            replacement: #"Node(name: "FabricPresentation", level: 8, kind: .mainActorLibrary, deps: ["FabricStrings", "#,
            expectedMessage: "FabricPresentation reaches FabricStrings, which every new string changes"),
        ManifestViolation(
            name: "FabricStrings added to FabricNotify",
            original: #"Node(name: "FabricNotify", level: 6, kind: .library, deps: ["#,
            replacement: #"Node(name: "FabricNotify", level: 6, kind: .library, deps: ["FabricStrings", "#,
            expectedMessage: "FabricNotify reaches FabricStrings, which every new string changes"),
        ManifestViolation(
            name: "FabricStrings reached through FabricSync",
            original: #"Node(name: "FabricSync", level: 5, kind: .library, deps: ["#,
            replacement: #"Node(name: "FabricSync", level: 5, kind: .library, deps: ["FabricStrings", "#,
            expectedMessage: "FabricNotify reaches FabricStrings, which every new string changes"),
        ManifestViolation(
            name: "FabricStrings added to FabricAgentRole",
            original: agentRoleDeps,
            replacement: agentRoleDeps + #""FabricStrings", "#,
            expectedMessage: "FabricAgentRole reaches FabricStrings, which every new string changes"),
        ManifestViolation(
            name: "FabricStrings added to FabricHostKit",
            original: #"Node(name: "FabricHostKit", level: 10, kind: .testSupport, deps: ["#,
            replacement: #"Node(name: "FabricHostKit", level: 10, kind: .testSupport, deps: ["FabricStrings", "#,
            expectedMessage: "FabricHostKit depends on FabricStrings, which every new string changes"),
    ]

    /// G10: only the wiring depends on the search engine under construction and only the two roles on the wiring, so
    /// nothing else above FabricSearch reaches it, directly or through a module it depends on; the target is named.
    static let offTheSearchEngine: [ManifestViolation] = [
        ManifestViolation(
            name: "FabricSearchEngine added to FabricRuntime",
            original: #"Node(name: "FabricRuntime", level: 7, kind: .library, deps: ["#,
            replacement: #"Node(name: "FabricRuntime", level: 7, kind: .library, deps: ["FabricSearchEngine", "#,
            expectedMessage: "FabricRuntime reaches FabricSearchEngine, whose interface changes daily; only the wiring and the roles reach it"),
        ManifestViolation(
            name: "FabricSearchEngine added to FabricPresentation",
            original: #"Node(name: "FabricPresentation", level: 8, kind: .mainActorLibrary, deps: ["#,
            replacement: #"Node(name: "FabricPresentation", level: 8, kind: .mainActorLibrary, deps: ["FabricSearchEngine", "#,
            expectedMessage: "FabricPresentation reaches FabricSearchEngine, whose interface changes daily; only the wiring and the roles reach it"),
        ManifestViolation(
            name: "FabricSearchEngine added to FabricPlatform, which FabricUI and both roles reach",
            original: #"Node(name: "FabricPlatform", level: 8, kind: .library, deps: ["#,
            replacement: #"Node(name: "FabricPlatform", level: 8, kind: .library, deps: ["FabricSearchEngine", "#,
            expectedMessage: "FabricPlatform reaches FabricSearchEngine, whose interface changes daily; only the wiring and the roles reach it"),
        ManifestViolation(
            name: "FabricSearchEngine added to FabricAppRole",
            original: appRoleDeps,
            replacement: appRoleDeps + #""FabricSearchEngine", "#,
            expectedMessage: "FabricAppRole depends on the search engine or its wiring; only the wiring depends on the engine, only the roles on the wiring"),
        ManifestViolation(
            name: "FabricSearchEngine added to FabricAgentRole, which reaches it only through the wiring",
            original: agentRoleDeps,
            replacement: agentRoleDeps + #""FabricSearchEngine", "#,
            expectedMessage: "FabricAgentRole depends on the search engine or its wiring; only the wiring depends on the engine, only the roles on the wiring"),
        ManifestViolation(
            name: "FabricSearchWiring added to FabricAgentAccess, which the agent's every tool rebuilds with",
            original: #"Node(name: "FabricAgentAccess", level: 8, kind: .library, deps: ["#,
            replacement: #"Node(name: "FabricAgentAccess", level: 8, kind: .library, deps: ["FabricSearchWiring", "#,
            expectedMessage: "FabricAgentAccess reaches FabricSearchEngine, whose interface changes daily; only the wiring and the roles reach it"),
        ManifestViolation(
            name: "FabricSearchWiring added to FabricHostKit, which composes no shipped process",
            original: #"Node(name: "FabricHostKit", level: 10, kind: .testSupport, deps: ["#,
            replacement: #"Node(name: "FabricHostKit", level: 10, kind: .testSupport, deps: ["FabricSearchWiring", "#,
            expectedMessage: "FabricHostKit reaches FabricSearchEngine, whose interface changes daily; only the wiring and the roles reach it"),
        ManifestViolation(
            name: "FabricSearchWiring, the one module that may reach the engine, added to FabricPlatform",
            original: #"Node(name: "FabricPlatform", level: 8, kind: .library, deps: ["#,
            replacement: #"Node(name: "FabricPlatform", level: 8, kind: .library, deps: ["FabricSearchWiring", "#,
            expectedMessage: "FabricPlatform reaches FabricSearchEngine, whose interface changes daily; only the wiring and the roles reach it"),
    ]

    /// G11: the test host never reaches FabricUI, so a change to the window's views rebuilds neither the host nor the
    /// host's and the system's tests.
    static let hostOffTheWindow: [ManifestViolation] = [
        ManifestViolation(
            name: "FabricUI added to FabricHostKit",
            original: #"Node(name: "FabricHostKit", level: 10, kind: .testSupport, deps: ["#,
            replacement: #"Node(name: "FabricHostKit", level: 10, kind: .testSupport, deps: ["FabricUI", "#,
            expectedMessage: "FabricHostKit reaches FabricUI; the test host drives the sign-in and session models of FabricPresentation"),
    ]

    /// The start of the agent role's row in the checked-in manifest, up to its dependency list, so the edits below
    /// hold however that list grows.
    private static let agentRoleDeps = #"Node(name: "FabricAgentRole", level: 9, kind: .library, deps: ["#

    /// The start of the app role's row in the checked-in manifest, up to its dependency list.
    private static let appRoleDeps = #"Node(name: "FabricAppRole", level: 10, kind: .mainActorLibrary, deps: ["#

    /// CR-W13-18: FabricTestTime is in G3's forbidden set and G4's test-support set, so neither role can link it.
    /// It depends on nothing else forbidden, so each edit fails only through its own entry. FabricTestStore and
    /// FabricTestServer have no such cases: they depend on FabricTestTime (and the store on FabricTestScratch), so
    /// an edit adding them fails through that dependency whatever their own entries say, and
    /// `TestSupportLayeringTests` pins those dependencies.
    static let manualClockSupport: [ManifestViolation] = [
        ManifestViolation(
            name: "FabricTestTime added to FabricAgentRole",
            original: agentRoleDeps,
            replacement: agentRoleDeps + #""FabricTestTime", "#,
            expectedMessage: "agent role reaches app-only code"),
        ManifestViolation(
            name: "FabricTestTime added to FabricAppRole",
            original: appRoleDeps,
            replacement: appRoleDeps + #""FabricTestTime", "#,
            expectedMessage: "bundled executable links test support"),
    ]
}

/// BB-A20: the manifest refuses layering, agent-closure and dispatch violations, and lint L15 refuses a
/// changed dispatch file.
@Suite(.scratchDirectory)
struct ManifestGraphTests {
    /// Evaluates a manifest copy placed alone in a scratch package folder.
    private func evaluate(manifest: String) async throws -> ProcessResult {
        let scratch = try Tooling.makeScratchDirectory()
        defer { try? FileManager.default.removeItem(at: scratch) }
        try manifest.write(to: scratch.appending(path: "Package.swift"), atomically: true, encoding: .utf8)
        return try await Tooling.run(
            URL(filePath: "/usr/bin/env"),
            arguments: ["swift", "package", "--package-path", scratch.path(), "dump-package"])
    }

    /// The checked-in manifest.
    private func checkedInManifest() throws -> String {
        try String(contentsOf: Tooling.repositoryRoot.appending(path: "Package.swift"), encoding: .utf8)
    }

    /// BB-A20: each scratch edit of the manifest (an upward edge, a forbidden agent dependency, a third
    /// `Fabric` dependency) must fail evaluation with the rule's own message. The manifest refuses by exiting, never
    /// by trapping: a trap is a crash the system writes a report of (`<folder>-manifest-….ips` in
    /// `~/Library/Logs/DiagnosticReports`), and the Swift runtime then prints "Fatal error" before the message.
    @Test(arguments: ManifestViolation.all)
    func manifestRejectsLayeringAndAgentClosureViolations(violation: ManifestViolation) async throws {
        // Arrange
        let manifest = try checkedInManifest()
        let edited = manifest.replacingOccurrences(of: violation.original, with: violation.replacement)

        // Act
        let result = try await evaluate(manifest: edited)

        // Assert
        #expect(edited != manifest)
        #expect(result.status != 0)
        #expect(result.standardError.contains("error: " + violation.expectedMessage), "\(result.standardError)")
        #expect(!result.standardError.contains("Fatal error"), "\(result.standardError)")
    }

    /// The manifest holds no call that traps (`precondition`, `fatalError`, `assert`, `assertionFailure`, a force
    /// unwrap of a lookup): each rule refuses through `require`, which exits, so no refusal writes a crash report.
    @Test func theManifestRefusesWithoutTrapping() throws {
        // Arrange
        let code = try checkedInManifest().components(separatedBy: "\n").filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }

        // Act
        let trapping = code.filter { line in
            ["precondition(", "fatalError(", "assert(", "assertionFailure(", "]!"].contains { line.contains($0) }
        }

        // Assert
        #expect(trapping == [])
        #expect(code.contains { $0.hasPrefix("func require(_ condition: Bool, _ message: String)") })
    }

    /// CR-W13-18: adding the manual clocks to either role fails evaluation with that role's rule, G3 for the agent
    /// role and G4 for the app role the executable bundles.
    @Test(arguments: ManifestViolation.manualClockSupport)
    func manifestKeepsTheManualClockSupportOutOfBothRoles(violation: ManifestViolation) async throws {
        // Arrange
        let manifest = try checkedInManifest()
        let edited = manifest.replacingOccurrences(of: violation.original, with: violation.replacement)

        // Act
        let result = try await evaluate(manifest: edited)

        // Assert
        #expect(edited != manifest)
        #expect(result.status != 0)
        #expect(result.standardError.contains("error: " + violation.expectedMessage), "\(result.standardError)")
        #expect(!result.standardError.contains("Fatal error"), "\(result.standardError)")
    }

    /// G9: a dependency on FabricStrings, the list of every key that each new string changes, fails evaluation when a
    /// module below the window gains it, directly or through a module it depends on.
    @Test(arguments: ManifestViolation.offTheWindowStrings)
    func manifestKeepsTheModulesBelowTheWindowOffEveryKey(violation: ManifestViolation) async throws {
        // Arrange
        let manifest = try checkedInManifest()
        let edited = manifest.replacingOccurrences(of: violation.original, with: violation.replacement)

        // Act
        let result = try await evaluate(manifest: edited)

        // Assert
        #expect(edited != manifest)
        #expect(result.status != 0)
        #expect(result.standardError.contains("error: " + violation.expectedMessage), "\(result.standardError)")
        #expect(!result.standardError.contains("Fatal error"), "\(result.standardError)")
    }

    /// G10: a dependency on FabricSearchEngine fails evaluation when any module above FabricSearch gains it, directly or
    /// through a module it depends on.
    @Test(arguments: ManifestViolation.offTheSearchEngine)
    func manifestKeepsTheLayersAboveSearchOffTheEngine(violation: ManifestViolation) async throws {
        // Arrange
        let manifest = try checkedInManifest()
        let edited = manifest.replacingOccurrences(of: violation.original, with: violation.replacement)

        // Act
        let result = try await evaluate(manifest: edited)

        // Assert
        #expect(edited != manifest)
        #expect(result.status != 0)
        #expect(result.standardError.contains("error: " + violation.expectedMessage), "\(result.standardError)")
        #expect(!result.standardError.contains("Fatal error"), "\(result.standardError)")
    }

    /// G11: FabricUI added to the test host's dependencies fails evaluation.
    @Test(arguments: ManifestViolation.hostOffTheWindow)
    func manifestKeepsTheTestHostOffTheWindow(violation: ManifestViolation) async throws {
        // Arrange
        let manifest = try checkedInManifest()
        let edited = manifest.replacingOccurrences(of: violation.original, with: violation.replacement)

        // Act
        let result = try await evaluate(manifest: edited)

        // Assert
        #expect(edited != manifest)
        #expect(result.status != 0)
        #expect(result.standardError.contains("error: " + violation.expectedMessage), "\(result.standardError)")
        #expect(!result.standardError.contains("Fatal error"), "\(result.standardError)")
    }

    /// Guards the checked-in manifest itself, so the failures above prove the edits and not a broken
    /// baseline.
    @Test func checkedInManifestEvaluatesAndListsTheDispatchingExecutable() async throws {
        // Arrange
        let manifest = try checkedInManifest()

        // Act
        let result = try await evaluate(manifest: manifest)

        // Assert
        #expect(result.status == 0)
        #expect(result.standardOutput.contains(#""name" : "Fabric""#))
        #expect(result.standardOutput.contains(#""name" : "FabricPlatformProbe""#))
    }

    /// BB G7: no target has a SwiftPM resource but FabricUI's catalogue of DESIGN.md 2.8's custom symbols and
    /// FabricTextLayout's fonts; every table Fabric reads is generated Swift.
    @Test func onlyTheSymbolCatalogueAndTheFontsAreSwiftPMResources() async throws {
        // Arrange
        let manifest = try await EvaluatedManifest.checkedIn()

        // Act
        let resources = manifest.resources

        // Assert
        #expect(resources == ["FabricUI": ["process Design/Symbols.xcassets"], "FabricTextLayout": ["copy Resources/Fonts"]])
    }

    /// BB G6: every target of the manifest has one row in BB 1.1's target table, whose Owner cell starts with one of
    /// the owners (PN, DC, EI, ES, AA) or, for a shared test-support target, says each owner keeps its own folder; the
    /// table names no target the manifest lacks.
    @Test func everyTargetHasOneOwnerInTheTargetTable() async throws {
        // Arrange
        let manifest = try await EvaluatedManifest.checkedIn()
        let backbone = try String(contentsOf: Tooling.repositoryRoot.appending(path: "docs/architecture/00-backbone.md"), encoding: .utf8)
        let lines = backbone.split(separator: "\n", omittingEmptySubsequences: false)
        let section = lines.drop { !$0.hasPrefix("### 1.1 ") }.dropFirst().prefix { !$0.hasPrefix("### ") }

        // Act
        var owners: [String: [String]] = [:]
        for line in section where line.hasPrefix("| ") {
            let cells = line.split(separator: "|", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
            guard cells.count > 4, cells[2].hasPrefix("`"), cells[2].hasSuffix("`") else {
                continue
            }
            let owner = cells[4].hasPrefix("each owner, own folder") ? "shared" : String(cells[4].prefix { $0.isLetter })
            owners[String(cells[2].dropFirst().dropLast()), default: []].append(owner)
        }

        // Assert
        let targets = manifest.regularTargets.union(manifest.executableTargets).union(manifest.binaryTargets)
        #expect(Set(owners.keys) == targets, "\(Set(owners.keys).symmetricDifference(targets).sorted())")
        #expect(owners.filter { $0.value.count != 1 || !["PN", "DC", "EI", "ES", "AA", "shared"].contains($0.value[0]) }.isEmpty, "\(owners)")
    }

    /// BB-A20: a dispatch file that differs from the template by a single statement is caught by L15, so no
    /// extra role can slip into the executable.
    @Test func dispatchFileThatDiffersByOneStatementFailsLintFifteen() async throws {
        // Arrange
        let root = try Tooling.makeScratchDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let template = try String(
            contentsOf: Tooling.repositoryRoot.appending(path: "scripts/templates/main.swift"), encoding: .utf8)
        try FileManager.default.createDirectory(
            at: root.appending(path: "scripts/templates"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(
            at: root.appending(path: "Sources/Fabric"), withIntermediateDirectories: true)
        try template.write(
            to: root.appending(path: "scripts/templates/main.swift"), atomically: true, encoding: .utf8)
        try (template + "AppRole.run()\n").write(
            to: root.appending(path: "Sources/Fabric/main.swift"), atomically: true, encoding: .utf8)

        // Act
        let result = try await Tooling.run(
            Tooling.script("lint.sh"), arguments: ["--root", root.path(), "--rules", "L15"])

        // Assert
        #expect(result.status == 1)
        #expect(result.standardOutput.contains("L15 Sources/Fabric/main.swift:1: differs from scripts/templates/main.swift"))
    }

    /// Keeps the committed `Sources/Fabric/main.swift` equal to the template that L15 compares against.
    @Test func checkedInDispatchFileIsByteIdenticalToTheTemplate() throws {
        // Arrange
        let template = try Data(contentsOf: Tooling.repositoryRoot.appending(path: "scripts/templates/main.swift"))

        // Act
        let dispatch = try Data(contentsOf: Tooling.repositoryRoot.appending(path: "Sources/Fabric/main.swift"))

        // Assert
        #expect(dispatch == template)
    }
}
