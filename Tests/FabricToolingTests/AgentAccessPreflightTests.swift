import FabricTestScratchTesting
import Foundation
import Testing

/// `scripts/test.sh`'s agent-access preflight (AA 17, CR-W12-56): the official MCP Python SDK at its pinned version
/// and the pinned schemas of the three revisions Fabric serves, never a silent skip.
@Suite(.scratchDirectory)
struct AgentAccessPreflightTests {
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

    @Test func schemaPinRefusesAChangedSchemaByName() async throws {
        let pinned = Tooling.repositoryRoot.appending(path: ".tools/mcp-spec", directoryHint: .isDirectory)
        let copy = try Self.schemaCopy(from: pinned)
        let intact = try Self.schemaCopy(from: pinned)
        try Self.damageSchema(in: copy)
        let python = Tooling.repositoryRoot.appending(path: ".tools/venv/bin/python")

        let good = try await Tooling.run(python, arguments: ["-I", Tooling.script("mcp-spec.py").path(percentEncoded: false), intact.path(percentEncoded: false)])
        let bad = try await Tooling.run(python, arguments: ["-I", Tooling.script("mcp-spec.py").path(percentEncoded: false), copy.path(percentEncoded: false)])

        #expect(good.status == 0, "\(good.standardError)")
        #expect(bad.status == 1)
        #expect(bad.standardError.contains("2025-06-18/schema.json does not have its pinned SHA-256"))
    }

    /// Damaging a copy made through worktree tools and schema directory links leaves the source bytes intact.
    @Test func changingACopiedSchemaLeavesItsSymlinkedSourceIntact() throws {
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

        let copy = try Self.schemaCopy(from: linkedTools.appending(path: "mcp-spec", directoryHint: .isDirectory))
        try Self.damageSchema(in: copy)

        #expect(try Data(contentsOf: pinned.appending(path: Self.damagedSchema)) == bytes)
        #expect(try Data(contentsOf: copy.appending(path: Self.damagedSchema)) == bytes + Data(" ".utf8))
    }
}
