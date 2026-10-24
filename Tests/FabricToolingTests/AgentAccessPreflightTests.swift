import FabricTestScratchTesting
import Foundation
import Testing

/// `scripts/test.sh`'s agent-access preflight (AA 17, CR-W12-56): the official MCP Python SDK at its pinned version
/// and the pinned schemas of the three revisions Fabric serves, never a silent skip.
@Suite(.scratchDirectory)
struct AgentAccessPreflightTests {
    /// A stand-in Python that passes every module import and reports `version` for the SDK, or no SDK at all.
    private static func python(reporting version: String?) throws -> URL {
        let folder = try Tooling.makeScratchDirectory()
        let script = folder.appending(path: "python")
        let answer = version.map { "echo \($0); exit 0" } ?? "exit 1"
        try "#!/bin/sh\ncase \"$*\" in *importlib.metadata*) \(answer) ;; esac\nexit 0\n".write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path(percentEncoded: false))
        return script
    }

    /// A Python without the SDK, or with another version of it, stops the runner in preflight naming the version it
    /// found and the pinned one, before lint or any build.
    @Test("testScriptFailsWhenTheMcpSdkIsMissingOrNotPinned")
    func runnerScriptFailsWhenTheMcpSdkIsMissingOrNotPinned() throws {
        // Arrange
        let missing = try Self.python(reporting: nil)
        let older = try Self.python(reporting: "2.2.0")
        let tuwunel = try Self.python(reporting: "2.3.0")

        // Act
        let withoutSDK = try Tooling.run(
            Tooling.script("test.sh"), arguments: ["unit"],
            environment: ["FABRIC_PYTHON": missing.path(percentEncoded: false), "FABRIC_TUWUNEL": tuwunel.path(percentEncoded: false)])
        let withOlderSDK = try Tooling.run(
            Tooling.script("test.sh"), arguments: ["unit"],
            environment: ["FABRIC_PYTHON": older.path(percentEncoded: false), "FABRIC_TUWUNEL": tuwunel.path(percentEncoded: false)])

        // Assert
        #expect(withoutSDK.status == 1)
        #expect(withoutSDK.standardError.contains("the MCP Python SDK in \(missing.path(percentEncoded: false)) is missing, not the pinned mcp 2.3.0"))
        #expect(withOlderSDK.status == 1)
        #expect(withOlderSDK.standardError.contains("is 2.2.0, not the pinned mcp 2.3.0"))
        #expect(!withOlderSDK.standardError.contains("lint"))
    }

    /// The schema pin accepts the pinned files and refuses a changed one by name, without fetching anything.
    @Test func schemaPinRefusesAChangedSchemaByName() throws {
        // Arrange
        let pinned = Tooling.repositoryRoot.appending(path: ".tools/mcp-spec", directoryHint: .isDirectory)
        let copy = try Tooling.makeScratchDirectory().appending(path: "mcp-spec", directoryHint: .isDirectory)
        try FileManager.default.copyItem(at: pinned, to: copy)
        let intact = try Tooling.makeScratchDirectory().appending(path: "mcp-spec", directoryHint: .isDirectory)
        try FileManager.default.copyItem(at: pinned, to: intact)
        let changed = copy.appending(path: "2025-06-18/schema.json")
        try (try String(contentsOf: changed, encoding: .utf8) + " ").write(to: changed, atomically: true, encoding: .utf8)
        let python = Tooling.repositoryRoot.appending(path: ".tools/venv/bin/python")

        // Act
        let good = try Tooling.run(python, arguments: ["-I", Tooling.script("mcp-spec.py").path(percentEncoded: false), intact.path(percentEncoded: false)])
        let bad = try Tooling.run(python, arguments: ["-I", Tooling.script("mcp-spec.py").path(percentEncoded: false), copy.path(percentEncoded: false)])

        // Assert
        #expect(good.status == 0, "\(good.standardError)")
        #expect(bad.status == 1)
        #expect(bad.standardError.contains("2025-06-18/schema.json does not have its pinned SHA-256"))
    }
}
