import FabricTestScratchTesting
import Foundation
import Testing

/// `scripts/check-unloggable.sh` against a compiled fixture module with one safe and one leaky wrapper.
@Suite(.scratchDirectory)
struct UnloggableScriptTests {
    /// A scratch folder with the compiled `Wrap` module.
    private struct WrapperModule {
        /// Scratch folder removed by the caller.
        let scratch: URL
    }

    /// Compiles the fixture `Wrap` module with one unloggable and one loggable type under a `-package-name`.
    private func compileModule(packageName: String = "fixture") async throws -> WrapperModule {
        let scratch = try Tooling.makeScratchDirectory()
        let source = """
            package struct Safe: CustomReflectable {
                package var customMirror: Mirror { Mirror(self, children: []) }
            }
            package struct Leaky: CustomStringConvertible {
                package var description: String { "leaked" }
            }
            """
        try source.write(to: scratch.appending(path: "Wrap.swift"), atomically: true, encoding: .utf8)
        let build = try await Tooling.run(
            URL(filePath: "/usr/bin/env"),
            arguments: [
                "swiftc", "-emit-module", "-module-name", "Wrap", "-package-name", packageName, "-swift-version", "6",
                "-parse-as-library", "-emit-module-path", scratch.appending(path: "Wrap.swiftmodule").path(),
                scratch.appending(path: "Wrap.swift").path(), "-c", "-o", "/dev/null",
            ])
        #expect(build.status == 0)
        return WrapperModule(scratch: scratch)
    }

    /// Runs the script over a table that names types of the fixture module.
    private func check(_ module: WrapperModule, table: String) async throws -> ProcessResult {
        let tableURL = module.scratch.appending(path: "table.txt")
        try table.write(to: tableURL, atomically: true, encoding: .utf8)
        return try await Tooling.run(
            Tooling.script("check-unloggable.sh"),
            arguments: [
                "--table", tableURL.path(), "--modules-dir", module.scratch.path(), "--package-name", "fixture",
            ])
    }

    /// A wrapper without a string conversion is rejected by the compiler inside a logger interpolation, which
    /// is what the check requires.
    @Test func checkPassesWhenTheWrapperFailsToCompileInALogger() async throws {
        // Arrange
        let module = try await compileModule()
        defer { try? FileManager.default.removeItem(at: module.scratch) }

        // Act
        let result = try await check(module, table: "Wrap Safe\n")

        // Assert
        #expect(result.status == 0)
        #expect(result.standardError.contains("Wrap.Safe is unloggable"))
    }

    /// A wrapper that gained `CustomStringConvertible` compiles inside a logger and must fail the check.
    @Test func checkFailsWhenAWrapperCompilesInALogger() async throws {
        // Arrange
        let module = try await compileModule()
        defer { try? FileManager.default.removeItem(at: module.scratch) }

        // Act
        let result = try await check(module, table: "Wrap Safe Leaky\n")

        // Assert
        #expect(result.status == 1)
        #expect(result.standardError.contains("Wrap.Safe is unloggable"))
        #expect(result.standardError.contains("Wrap.Leaky compiles inside a logger"))
    }

    /// A compile error for any other reason than the missing conformance proves nothing and must fail the
    /// check.
    @Test func checkFailsWhenTheWrapperTypeDoesNotExist() async throws {
        // Arrange
        let module = try await compileModule()
        defer { try? FileManager.default.removeItem(at: module.scratch) }

        // Act
        let result = try await check(module, table: "Wrap Missing\n")

        // Assert
        #expect(result.status == 1)
        #expect(result.standardError.contains("Wrap.Missing failed for an unexpected reason"))
        #expect(result.standardError.contains("cannot find type 'Missing'"))
    }

    /// A table row naming a module that does not exist fails the check instead of counting as unloggable.
    @Test func checkFailsWhenTheModuleCannotBeImported() async throws {
        // Arrange
        let module = try await compileModule()
        defer { try? FileManager.default.removeItem(at: module.scratch) }

        // Act
        let result = try await check(module, table: "NoSuchModule Safe\n")

        // Assert
        #expect(result.status == 1)
        #expect(result.standardError.contains("NoSuchModule.Safe failed for an unexpected reason"))
    }

    /// Runs the script from a checkout folder named like a worktree or a dotted clone, with no `--package-name`.
    ///
    /// SwiftPM turns every character outside `[a-z0-9_]` of the lower-cased folder name into `_`, and the script
    /// has to derive the same `-package-name` or `package` types stop being visible to its snippets.
    @Test func checkDerivesTheSwiftPMPackageNameFromAFolderWithHyphensAndDots() async throws {
        // Arrange
        let module = try await compileModule(packageName: "verify_copy_v2")
        defer { try? FileManager.default.removeItem(at: module.scratch) }
        let scripts = module.scratch.appending(path: "Verify-Copy.v2/scripts", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: scripts, withIntermediateDirectories: true)
        try FileManager.default.copyItem(
            at: Tooling.script("check-unloggable.sh"), to: scripts.appending(path: "check-unloggable.sh"))
        let tableURL = module.scratch.appending(path: "table.txt")
        try "Wrap Safe\n".write(to: tableURL, atomically: true, encoding: .utf8)

        // Act
        let result = try await Tooling.run(
            scripts.appending(path: "check-unloggable.sh"),
            arguments: ["--table", tableURL.path(), "--modules-dir", module.scratch.path()])

        // Assert
        #expect(result.status == 0)
        #expect(result.standardError.contains("Wrap.Safe is unloggable"))
    }
}
