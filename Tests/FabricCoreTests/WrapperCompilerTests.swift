import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing

/// The FabricCore wrappers fail to compile in a logger, both `os.Logger` and the `Log` facade every Fabric call site
/// logs through (part of BB-A17, BB 7.3, F14), checked by the real compiler against this test build's FabricCore.
///
/// A suite of its own because its one test spawns `scripts/check-unloggable.sh`, whose `swiftc -typecheck` loads
/// FabricCore: the test's cost is that child process, as for FabricToolingTests, so scripts/test-classes.txt gives this
/// suite the `process` class (TESTING.md rule 6) while the rest of FabricCoreTests stays `unit`.
@Suite(.scratchDirectory) struct WrapperCompilerTests {
    /// The `-package-name` SwiftPM gives the modules of the package checked out at `root`: the package
    /// identity (the lower-cased folder name) made a C99 extended identifier, every character that cannot
    /// appear in one becoming `_` and a leading digit too. A checkout named `verify-copy` builds its
    /// modules with `verify_copy`, so passing the folder name unchanged would hide every `package` type
    /// from the snippets.
    private func swiftPMPackageName(ofCheckoutAt root: URL) -> String {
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
    /// the test, the way FabricToolingTests' `Tooling.run` awaits its children.
    private func runToEnd(_ process: Process) async throws {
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

    /// Part of BB-A17: runs `scripts/check-unloggable.sh` over the FabricCore wrappers against the modules of
    /// this test build, so no second SwiftPM build is started while the test runs and the facade checked is the
    /// `LogInterpolation` this build compiled: an overload that accepted a wrapper fails it. The script makes its work
    /// folder under TMPDIR, so the child gets a TMPDIR inside the scope; a killed or timed-out run then leaves
    /// nothing in the per-user temporary folder. Its report goes to a file in the scope, so no pipe can fill and
    /// stall the child.
    @Test func everyCoreWrapperFailsToCompileInALogger() async throws {
        // Arrange
        let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let arguments = ProcessInfo.processInfo.arguments
        let testBinary = arguments.firstIndex(of: "--test-bundle-path").map { URL(filePath: arguments[$0 + 1]) }
        let bundle = testBinary.flatMap { binary in
            sequence(first: binary) { $0.deletingLastPathComponent() }.prefix(6).first { $0.pathExtension == "xctest" }
        }
        let modules = bundle?.deletingLastPathComponent() ?? root.appending(path: ".build/debug", directoryHint: .isDirectory)
        let scratch = try TestScratch.newFolder(named: "unloggable")
        let table = scratch.appending(path: "table.txt")
        try "FabricCore AccessToken RefreshToken OAuthClientSecret SecretBytes Passphrase RecoveryKeyText UserText\n"
            .write(to: table, atomically: true, encoding: .utf8)
        let reportFile = scratch.appending(path: "report.txt")
        try Data().write(to: reportFile)
        let process = Process()
        process.executableURL = root.appending(path: "scripts/check-unloggable.sh")
        process.arguments = [
            "--table", table.path(percentEncoded: false), "--modules-dir",
            modules.path(percentEncoded: false), "--package-name", swiftPMPackageName(ofCheckoutAt: root),
        ]
        let childTemporary = try TestScratch.newFolder(named: "unloggable-tmp")
        process.environment = ProcessInfo.processInfo.environment.merging(["TMPDIR": childTemporary.path(percentEncoded: false)]) { _, new in new }
        let reportHandle = try FileHandle(forWritingTo: reportFile)
        process.standardError = reportHandle
        process.standardOutput = FileHandle.nullDevice

        // Act
        try await runToEnd(process)
        try reportHandle.close()
        let report = try String(contentsOf: reportFile, encoding: .utf8)

        // Assert
        #expect(process.terminationStatus == 0, "\(report)")
        for wrapper in ["AccessToken", "RefreshToken", "OAuthClientSecret", "SecretBytes", "Passphrase", "RecoveryKeyText", "UserText"] {
            #expect(report.contains("FabricCore.\(wrapper) is unloggable"))
        }
    }
}
