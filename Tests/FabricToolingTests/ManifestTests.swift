import FabricTestScratchTesting
import Foundation
import Testing

/// A scratch edit of `Package.swift` that must make manifest evaluation fail.
struct ManifestViolation: Sendable, CustomTestStringConvertible {
    /// The dependency edge inserted into the scratch manifest.
    let target: String
    let dependency: String
    /// The rule that must reject that edge.
    let expectedMessage: String

    var testDescription: String { "\(target) -> \(dependency)" }

    /// Insert one edge without copying levels, target kinds or existing dependency lists into the tests.
    func addingEdge(to manifest: String) throws -> String {
        let node = try #require(manifest.range(of: "Node(name: \"\(target)\","))
        let row = manifest[node.upperBound...].prefix { !$0.isNewline }
        let dependencies = try #require(row.range(of: "deps: ["))
        var edited = manifest
        edited.insert(contentsOf: "\"\(dependency)\", ", at: dependencies.upperBound)
        return edited
    }

    static let all: [ManifestViolation] = [
        .init(target: "FabricCore", dependency: "FabricProtocol", expectedMessage: "layering violation: FabricCore -> FabricProtocol"),
        .init(target: "FabricAgentRole", dependency: "FabricUI", expectedMessage: "layering violation: FabricAgentRole -> FabricUI"),
        .init(target: "FabricAgentRole", dependency: "FabricPresentation", expectedMessage: "agent role reaches app-only code"),
        .init(target: "Fabric", dependency: "FabricUI", expectedMessage: "the executable only dispatches roles"),
        .init(target: "FabricAppRole", dependency: "FabricTestDoubles", expectedMessage: "bundled executable links test support"),
        .init(target: "FabricSearch", dependency: "FabricE2EE", expectedMessage: "FabricSearch must not reach FabricE2EE"),

        .init(target: "FabricPresentation", dependency: "FabricStrings", expectedMessage: "FabricPresentation reaches FabricStrings, which every new string changes"),
        .init(target: "FabricNotify", dependency: "FabricStrings", expectedMessage: "FabricNotify reaches FabricStrings, which every new string changes"),
        .init(target: "FabricSync", dependency: "FabricStrings", expectedMessage: "FabricNotify reaches FabricStrings, which every new string changes"),
        .init(target: "FabricAgentRole", dependency: "FabricStrings", expectedMessage: "FabricAgentRole reaches FabricStrings, which every new string changes"),
        .init(target: "FabricHostKit", dependency: "FabricStrings", expectedMessage: "FabricHostKit depends on FabricStrings, which every new string changes"),

        .init(target: "FabricRuntime", dependency: "FabricSearchEngine",
            expectedMessage: "FabricRuntime reaches FabricSearchEngine, whose interface changes daily; only the wiring and the roles reach it"),
        .init(target: "FabricPresentation", dependency: "FabricSearchEngine",
            expectedMessage: "FabricPresentation reaches FabricSearchEngine, whose interface changes daily; only the wiring and the roles reach it"),
        .init(target: "FabricPlatform", dependency: "FabricSearchEngine",
            expectedMessage: "FabricPlatform reaches FabricSearchEngine, whose interface changes daily; only the wiring and the roles reach it"),
        .init(target: "FabricAppRole", dependency: "FabricSearchEngine",
            expectedMessage: "FabricAppRole depends on the search engine or its wiring; only the wiring depends on the engine, only the roles on the wiring"),
        .init(target: "FabricAgentRole", dependency: "FabricSearchEngine",
            expectedMessage: "FabricAgentRole depends on the search engine or its wiring; only the wiring depends on the engine, only the roles on the wiring"),
        .init(target: "FabricAgentAccess", dependency: "FabricSearchWiring",
            expectedMessage: "FabricAgentAccess reaches FabricSearchEngine, whose interface changes daily; only the wiring and the roles reach it"),
        .init(target: "FabricHostKit", dependency: "FabricSearchWiring",
            expectedMessage: "FabricHostKit reaches FabricSearchEngine, whose interface changes daily; only the wiring and the roles reach it"),
        .init(target: "FabricPlatform", dependency: "FabricSearchWiring",
            expectedMessage: "FabricPlatform reaches FabricSearchEngine, whose interface changes daily; only the wiring and the roles reach it"),

        .init(target: "FabricHostKit", dependency: "FabricUI",
            expectedMessage: "FabricHostKit reaches FabricUI; the test host drives the sign-in and session models of FabricPresentation"),

        .init(target: "FabricAgentRole", dependency: "FabricTestTime", expectedMessage: "agent role reaches app-only code"),
        .init(target: "FabricAppRole", dependency: "FabricTestTime", expectedMessage: "bundled executable links test support"),
    ]
}

/// Verifies the executable and its dependency boundaries in the evaluated manifest.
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
    func manifestRejectsProhibitedDependencies(violation: ManifestViolation) async throws {
        // Arrange
        let manifest = try checkedInManifest()
        let edited = try violation.addingEdge(to: manifest)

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
}
