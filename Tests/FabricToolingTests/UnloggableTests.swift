import Foundation
import Testing

/// `scripts/check-unloggable.sh` against a compiled fixture module with one safe and one leaky wrapper.
struct UnloggableScriptTests {
    /// A scratch folder with the compiled `Wrap` module.
    private struct WrapperModule {
        /// Scratch folder removed by the caller.
        let scratch: URL
    }

    /// Compiles the fixture `Wrap` module with one unloggable and one loggable type.
    private func compileModule() throws -> WrapperModule {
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
        let build = try Tooling.run(
            URL(filePath: "/usr/bin/env"),
            arguments: [
                "swiftc", "-emit-module", "-module-name", "Wrap", "-package-name", "fixture", "-swift-version", "6",
                "-parse-as-library", "-emit-module-path", scratch.appending(path: "Wrap.swiftmodule").path(),
                scratch.appending(path: "Wrap.swift").path(), "-c", "-o", "/dev/null",
            ])
        #expect(build.status == 0)
        return WrapperModule(scratch: scratch)
    }

    /// Runs the script over a table that names types of the fixture module.
    private func check(_ module: WrapperModule, table: String) throws -> ProcessResult {
        let tableURL = module.scratch.appending(path: "table.txt")
        try table.write(to: tableURL, atomically: true, encoding: .utf8)
        return try Tooling.run(
            Tooling.script("check-unloggable.sh"),
            arguments: [
                "--table", tableURL.path(), "--modules-dir", module.scratch.path(), "--package-name", "fixture",
            ])
    }

    @Test func checkPassesWhenTheWrapperFailsToCompileInALogger() throws {
        // Arrange
        let module = try compileModule()
        defer { try? FileManager.default.removeItem(at: module.scratch) }

        // Act
        let result = try check(module, table: "Wrap Safe\n")

        // Assert
        #expect(result.status == 0)
        #expect(result.standardError.contains("Wrap.Safe is unloggable"))
    }

    @Test func checkFailsWhenAWrapperCompilesInALogger() throws {
        // Arrange
        let module = try compileModule()
        defer { try? FileManager.default.removeItem(at: module.scratch) }

        // Act
        let result = try check(module, table: "Wrap Safe Leaky\n")

        // Assert
        #expect(result.status == 1)
        #expect(result.standardError.contains("Wrap.Safe is unloggable"))
        #expect(result.standardError.contains("Wrap.Leaky compiles inside a logger"))
    }

    @Test func checkFailsWhenTheWrapperTypeDoesNotExist() throws {
        // Arrange
        let module = try compileModule()
        defer { try? FileManager.default.removeItem(at: module.scratch) }

        // Act
        let result = try check(module, table: "Wrap Missing\n")

        // Assert
        #expect(result.status == 1)
        #expect(result.standardError.contains("Wrap.Missing failed for an unexpected reason"))
        #expect(result.standardError.contains("cannot find type 'Missing'"))
    }

    @Test func checkFailsWhenTheModuleCannotBeImported() throws {
        // Arrange
        let module = try compileModule()
        defer { try? FileManager.default.removeItem(at: module.scratch) }

        // Act
        let result = try check(module, table: "NoSuchModule Safe\n")

        // Assert
        #expect(result.status == 1)
        #expect(result.standardError.contains("NoSuchModule.Safe failed for an unexpected reason"))
    }
}
