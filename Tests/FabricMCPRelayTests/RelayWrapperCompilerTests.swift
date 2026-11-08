import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing

/// Agent access's rows of `scripts/check-unloggable.sh` (agent access 5.1, 13; CR-W12-55): what carries an agent's
/// arguments, results and raw lines, FabricJSON's `JSONValue` and `JSONView` and the relay's `BridgeFrame` and
/// `AgentFrame`, fails to compile in `os.Logger` and through the `Log` facade, checked by the real compiler against
/// this test build's modules.
///
/// A suite of its own because its one test spawns `scripts/check-unloggable.sh`, whose `swiftc -typecheck` loads the
/// modules: scripts/test-classes.txt gives it the `process` class (TESTING.md rule 6), as FabricCoreTests'
/// `WrapperCompilerTests`, while the rest of FabricMCPRelayTests stays `unit`.
@Suite(.scratchDirectory) struct RelayWrapperCompilerTests {
    /// The modules whose rows of the script's default table this suite checks.
    private static let modules: Set<String> = ["FabricJSON", "FabricMCPRelay"]

    /// The checkout this test file belongs to.
    private static let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    /// The rows of the script's own default table whose module is one of `modules`, so the test checks the table that
    /// ships: a row removed from it leaves the table empty or short, and the script or the assertions fail.
    private static func shippedRows() throws -> [String] {
        let script = try String(contentsOf: root.appending(path: "scripts/check-unloggable.sh"), encoding: .utf8)
        guard let start = script.range(of: "DEFAULT_TABLE='\n"), let end = script.range(of: "\n'\n", range: start.upperBound..<script.endIndex) else {
            return []
        }
        return script[start.upperBound..<end.lowerBound].split(separator: "\n").map(String.init).filter { row in
            row.split(separator: " ").first.map { modules.contains(String($0)) } ?? false
        }
    }

    /// The `-package-name` SwiftPM gives the modules of the package checked out at `root`: the lower-cased folder name
    /// made a C99 extended identifier, every character that cannot appear in one becoming `_` and a leading digit too.
    private static func swiftPMPackageName(ofCheckoutAt root: URL) -> String {
        let identity = root.lastPathComponent.lowercased().precomposedStringWithCanonicalMapping.unicodeScalars
        let mangled = String(
            String.UnicodeScalarView(
                identity.map { scalar in
                    switch scalar {
                    case "a"..."z", "A"..."Z", "0"..."9", "_": scalar
                    case _ where !scalar.isASCII && scalar.properties.isAlphabetic: scalar
                    default: "_"
                    }
                }))
        guard let first = mangled.first, first.isWholeNumber else {
            return mangled
        }
        return "_" + mangled.dropFirst()
    }

    /// Runs `process` to its end without holding a thread of the cooperative pool: its termination handler resumes
    /// the test.
    private static func runToEnd(_ process: Process) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            process.terminationHandler = { _ in continuation.resume() }
            do {
                try process.run()
            } catch {
                process.terminationHandler = nil
                continuation.resume(throwing: error)
            }
        }
    }

    /// The script, given the default table's FabricJSON and FabricMCPRelay rows, finds every one of the four types
    /// unloggable against this build's modules: an overload or conformance that let one into a log line fails it, and
    /// so does a row missing from the shipped table.
    @Test func agentAccessWireValuesAndRelayFramesFailToCompileInALogger() async throws {
        // Arrange
        let arguments = ProcessInfo.processInfo.arguments
        let testBinary = arguments.firstIndex(of: "--test-bundle-path").map { URL(filePath: arguments[$0 + 1]) }
        let bundle = testBinary.flatMap { binary in
            sequence(first: binary) { $0.deletingLastPathComponent() }.prefix(6).first { $0.pathExtension == "xctest" }
        }
        let modules = bundle?.deletingLastPathComponent() ?? Self.root.appending(path: ".build/debug", directoryHint: .isDirectory)
        let scratch = try TestScratch.newFolder(named: "unloggable")
        let table = scratch.appending(path: "table.txt")
        try (Self.shippedRows().joined(separator: "\n") + "\n").write(to: table, atomically: true, encoding: .utf8)
        let reportFile = scratch.appending(path: "report.txt")
        try Data().write(to: reportFile)
        let process = Process()
        process.executableURL = Self.root.appending(path: "scripts/check-unloggable.sh")
        process.arguments = [
            "--table", table.path(percentEncoded: false), "--modules-dir",
            modules.path(percentEncoded: false), "--package-name", Self.swiftPMPackageName(ofCheckoutAt: Self.root),
        ]
        let childTemporary = try TestScratch.newFolder(named: "unloggable-tmp")
        process.environment = ProcessInfo.processInfo.environment.merging(["TMPDIR": childTemporary.path(percentEncoded: false)]) { _, new in new }
        let reportHandle = try FileHandle(forWritingTo: reportFile)
        process.standardError = reportHandle
        process.standardOutput = FileHandle.nullDevice

        // Act
        try await Self.runToEnd(process)
        try reportHandle.close()
        let report = try String(contentsOf: reportFile, encoding: .utf8)

        // Assert
        #expect(process.terminationStatus == 0, "\(report)")
        for wrapper in ["FabricJSON.JSONValue", "FabricJSON.JSONView", "FabricMCPRelay.BridgeFrame", "FabricMCPRelay.AgentFrame"] {
            #expect(report.contains("\(wrapper) is unloggable"), "\(report)")
        }
    }
}
