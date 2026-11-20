import FabricTestScratchTesting
import Foundation
import Testing

/// `scripts/test.sh`'s agent-access preflight (AA 17, CR-W12-56): the official MCP Python SDK at its pinned version
/// and the pinned schemas of the three revisions Fabric serves, never a silent skip.
@Suite(.scratchDirectory)
struct AgentAccessPreflightTests {
    /// A throwaway repository (`RunnerStandIns`) whose `scripts/test.sh` links to the real runner, so a runner that got
    /// past the gate would leave a line in the stand-in lint or `swift` log. The link matters for speed: macOS checks a
    /// newly written script on its first run, which costs several tenths of a second, so no script a test writes may
    /// run while the gate holds.
    private static func repository() async throws -> RunnerStandIns {
        let repository = try await RunnerStandIns.make()
        try FileManager.default.removeItem(at: repository.runner)
        try FileManager.default.createSymbolicLink(at: repository.runner, withDestinationURL: Tooling.script("test.sh"))
        return repository
    }

    /// The environment of `repository` with the checked-in stand-in Python, which passes every module import and
    /// reports `version` for the MCP SDK (no SDK when nil), and `/usr/bin/true` as tuwunel: files macOS has run before.
    private static func environment(of repository: RunnerStandIns, reportingSDK version: String?) -> [String: String] {
        var environment = repository.environment
        environment["FABRIC_PYTHON"] = python.path(percentEncoded: false)
        environment["FABRIC_TUWUNEL"] = "/usr/bin/true"
        environment["FAKE_MCP_SDK_VERSION"] = version
        return environment
    }

    /// The checked-in stand-in Python.
    private static let python = URL(filePath: #filePath).deletingLastPathComponent()
        .appending(path: "Fixtures/preflight/python")

    /// The two pinned schema files for each revision checked by `scripts/mcp-spec.py`.
    private static let schemaPaths = ["2025-06-18", "2025-11-25", "2026-07-28"].flatMap { revision in
        ["\(revision)/schema.json", "\(revision)/schema.ts"]
    }

    /// The pinned JSON whose bytes the corrupt fixture changes.
    private static let damagedSchema = "2025-06-18/schema.json"

    /// Resolves the source and copies the pinned bytes into new scratch files so no link can survive into the snapshot.
    private static func schemaCopy(from source: URL) throws -> URL {
        let pinned = source.resolvingSymlinksInPath()
        let copy = try Tooling.makeScratchDirectory().appending(path: "mcp-spec", directoryHint: .isDirectory)
        for path in schemaPaths {
            let destination = copy.appending(path: path)
            try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            let bytes = try Data(contentsOf: pinned.appending(path: path).resolvingSymlinksInPath())
            try bytes.write(to: destination)
        }
        return copy
    }

    /// Changes the digest of one schema in the test's snapshot.
    private static func damageSchema(in copy: URL) throws {
        let changed = copy.appending(path: damagedSchema)
        var bytes = try Data(contentsOf: changed)
        bytes.append(contentsOf: " ".utf8)
        try bytes.write(to: changed, options: .atomic)
    }

    /// A Python without the SDK stops an `all` run in preflight naming the interpreter and the pinned version, before
    /// lint or any build.
    @Test func allRunStopsBeforeLintWhenTheMcpSdkIsMissing() async throws {
        // Arrange
        let repository = try await Self.repository()
        defer { try? FileManager.default.removeItem(at: repository.scratch) }
        let environment = Self.environment(of: repository, reportingSDK: nil)

        // Act
        let result = try await Tooling.run(repository.runner, arguments: ["all"], environment: environment)

        // Assert
        #expect(result.status == 1)
        #expect(
            result.standardError.contains(
                "test.sh: the MCP Python SDK in \(Self.python.path(percentEncoded: false)) is missing, not the pinned mcp 2.3.0"))
        #expect(try repository.lines(of: repository.lintLog).isEmpty)
        #expect(try repository.lines(of: repository.swiftLog).isEmpty)
    }

    /// A Python with another version of the SDK stops an `all` run in preflight naming the version it found and the
    /// pinned one, before lint or any build.
    @Test func allRunStopsBeforeLintWhenTheMcpSdkIsNotThePinnedVersion() async throws {
        // Arrange
        let repository = try await Self.repository()
        defer { try? FileManager.default.removeItem(at: repository.scratch) }
        let environment = Self.environment(of: repository, reportingSDK: "2.2.0")

        // Act
        let result = try await Tooling.run(repository.runner, arguments: ["all"], environment: environment)

        // Assert
        #expect(result.status == 1)
        #expect(result.standardError.contains("is 2.2.0, not the pinned mcp 2.3.0"))
        #expect(try repository.lines(of: repository.lintLog).isEmpty)
        #expect(try repository.lines(of: repository.swiftLog).isEmpty)
    }

    /// The schema pin accepts the pinned files and refuses a changed one by name, without fetching anything.
    @Test func schemaPinRefusesAChangedSchemaByName() async throws {
        // Arrange
        let pinned = Tooling.repositoryRoot.appending(path: ".tools/mcp-spec", directoryHint: .isDirectory)
        let copy = try Self.schemaCopy(from: pinned)
        let intact = try Self.schemaCopy(from: pinned)
        try Self.damageSchema(in: copy)
        let python = Tooling.repositoryRoot.appending(path: ".tools/venv/bin/python")

        // Act
        let good = try await Tooling.run(python, arguments: ["-I", Tooling.script("mcp-spec.py").path(percentEncoded: false), intact.path(percentEncoded: false)])
        let bad = try await Tooling.run(python, arguments: ["-I", Tooling.script("mcp-spec.py").path(percentEncoded: false), copy.path(percentEncoded: false)])

        // Assert
        #expect(good.status == 0, "\(good.standardError)")
        #expect(bad.status == 1)
        #expect(bad.standardError.contains("2025-06-18/schema.json does not have its pinned SHA-256"))
    }

    /// Damaging a copy made through worktree tools and schema directory links leaves the source bytes intact.
    @Test func changingACopiedSchemaLeavesItsSymlinkedSourceIntact() throws {
        // Arrange
        let root = try Tooling.makeScratchDirectory()
        let pinned = root.appending(path: "pinned", directoryHint: .isDirectory)
        let tools = root.appending(path: "shared-tools", directoryHint: .isDirectory)
        let checkout = root.appending(path: "worktree", directoryHint: .isDirectory)
        let linkedTools = checkout.appending(path: ".tools", directoryHint: .isDirectory)
        let linkedSchemas = tools.appending(path: "mcp-spec", directoryHint: .isDirectory)
        let bytes = Data("{}\n".utf8)
        let files = FileManager.default
        for path in Self.schemaPaths {
            let file = pinned.appending(path: path)
            try files.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try bytes.write(to: file)
        }
        try files.createDirectory(at: tools, withIntermediateDirectories: false)
        try files.createDirectory(at: checkout, withIntermediateDirectories: false)
        try files.createSymbolicLink(at: linkedSchemas, withDestinationURL: pinned)
        try files.createSymbolicLink(at: linkedTools, withDestinationURL: tools)

        // Act
        let copy = try Self.schemaCopy(from: linkedTools.appending(path: "mcp-spec", directoryHint: .isDirectory))
        try Self.damageSchema(in: copy)

        // Assert
        #expect(try Data(contentsOf: pinned.appending(path: Self.damagedSchema)) == bytes)
        #expect(try Data(contentsOf: copy.appending(path: Self.damagedSchema)) == bytes + Data(" ".utf8))
    }
}
