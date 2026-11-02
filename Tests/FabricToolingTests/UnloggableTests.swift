import FabricTestScratchTesting
import Foundation
import Testing

/// `scripts/check-unloggable.sh`'s classification of what the compiler says about each wrapper, against a stand-in
/// `swiftc` that answers the way the compiler does (FabricIntegrationTests' `UnloggableContractTests` holds the real
/// compiler to the same wording): a type that needs a string conversion it lacks is unloggable, one that compiles inside
/// a logger fails the check, and any other compile error fails it as an unexpected reason.
@Suite(.scratchDirectory)
struct UnloggableScriptTests {
    /// A folder with the stand-in compiler first on `PATH` and the empty modules folder the script is pointed at.
    private struct Compiler {
        /// The scratch folder of the stand-ins.
        let scratch: URL
        /// The folder named by `--modules-dir`.
        let modules: URL
        /// One line per `swiftc` call: its arguments.
        let log: URL
        /// The environment of a run: the stand-in first on `PATH`, the modules it knows, and the types it reports as
        /// unloggable (missing the conformance) and as loggable (compiling inside a logger); any other type is
        /// missing from its module.
        let environment: [String: String]
    }

    /// Writes the stand-in `swiftc`: it logs its arguments; compiles the control snippet; answers `no such module` for
    /// a module outside `FAKE_SWIFTC_MODULES`; `requires that '<Type>' conform to` for a type of
    /// `FAKE_SWIFTC_UNLOGGABLE`; succeeds for one of `FAKE_SWIFTC_LOGGABLE`; `cannot find type` for any other.
    private func makeCompiler(unloggable: String, loggable: String) throws -> Compiler {
        let scratch = try Tooling.makeScratchDirectory()
        let bin = scratch.appending(path: "bin", directoryHint: .isDirectory)
        let modules = scratch.appending(path: "modules", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: modules, withIntermediateDirectories: true)
        let log = scratch.appending(path: "swiftc.log")
        let swiftc = bin.appending(path: "swiftc")
        try #"""
            #!/bin/bash
            echo "$*" >> "$SWIFTC_LOG"
            for snippet; do :; done
            grep -q 'category: "control"' "$snippet" && exit 0
            module="$(sed -n '2s/^import //p' "$snippet")"
            type="$(sed -n 's/^func log(_ value: \(.*\)) {$/\1/p' "$snippet")"
            case " $FAKE_SWIFTC_MODULES " in
                *" $module "*) ;;
                *) echo "$snippet:2:8: error: no such module '$module'"; exit 1 ;;
            esac
            case " $FAKE_SWIFTC_LOGGABLE " in *" $type "*) exit 0 ;; esac
            case " $FAKE_SWIFTC_UNLOGGABLE " in
                *" $type "*)
                    echo "$snippet:5:61: error: instance method 'appendInterpolation(_:align:privacy:)' requires that '$type' conform to 'CustomStringConvertible'"
                    exit 1 ;;
            esac
            echo "$snippet:4:20: error: cannot find type '$type' in scope"
            exit 1

            """#.write(to: swiftc, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: swiftc.path(percentEncoded: false))
        let path = "\(bin.path(percentEncoded: false)):\(ProcessInfo.processInfo.environment["PATH"] ?? "/usr/bin:/bin")"
        return Compiler(
            scratch: scratch, modules: modules, log: log,
            environment: [
                "PATH": path, "SWIFTC_LOG": log.path(percentEncoded: false), "FAKE_SWIFTC_MODULES": "Wrap",
                "FAKE_SWIFTC_UNLOGGABLE": unloggable, "FAKE_SWIFTC_LOGGABLE": loggable,
            ])
    }

    /// Runs the repository's script over `table` with the stand-in compiler and the package name `fixture`.
    private func check(_ compiler: Compiler, table: String) async throws -> ProcessResult {
        let tableURL = compiler.scratch.appending(path: "table.txt")
        try table.write(to: tableURL, atomically: true, encoding: .utf8)
        return try await Tooling.run(
            Tooling.script("check-unloggable.sh"),
            arguments: [
                "--table", tableURL.path(percentEncoded: false), "--modules-dir", compiler.modules.path(percentEncoded: false),
                "--package-name", "fixture",
            ],
            environment: compiler.environment)
    }

    /// The lines of the stand-in compiler's log.
    private func calls(of compiler: Compiler) throws -> [String] {
        try String(contentsOf: compiler.log, encoding: .utf8).split(separator: "\n").map(String.init)
    }

    /// A wrapper without a string conversion is rejected inside a logger interpolation, which is what the check
    /// requires; the control snippet is type-checked first, with the script's flags.
    @Test func checkPassesWhenTheWrapperFailsToCompileInALogger() async throws {
        // Arrange
        let compiler = try makeCompiler(unloggable: "Safe", loggable: "")
        let flags = "-typecheck -swift-version 6 -package-name fixture -I \(compiler.modules.path(percentEncoded: false))"

        // Act
        let result = try await check(compiler, table: "Wrap Safe\n")
        let calls = try calls(of: compiler)

        // Assert
        #expect(result.status == 0)
        #expect(result.standardError.contains("check-unloggable: Wrap.Safe is unloggable"))
        #expect(calls.count == 2)
        #expect(calls.first?.hasPrefix(flags) == true)
        #expect(calls.first?.hasSuffix("/control.swift") == true)
        #expect(calls.last?.hasSuffix("/Wrap-Safe.swift") == true)
    }

    /// A wrapper that gained `CustomStringConvertible` compiles inside a logger and fails the check, while its
    /// neighbour on the same row is still judged unloggable.
    @Test func checkFailsWhenAWrapperCompilesInALogger() async throws {
        // Arrange
        let compiler = try makeCompiler(unloggable: "Safe", loggable: "Leaky")

        // Act
        let result = try await check(compiler, table: "Wrap Safe Leaky\n")

        // Assert
        #expect(result.status == 1)
        #expect(result.standardError.contains("check-unloggable: Wrap.Safe is unloggable"))
        #expect(result.standardError.contains("check-unloggable: Wrap.Leaky compiles inside a logger"))
    }

    /// A compile error for any other reason than the missing conformance proves nothing and fails the check, echoing
    /// the compiler's first lines.
    @Test func checkFailsWhenTheWrapperTypeDoesNotExist() async throws {
        // Arrange
        let compiler = try makeCompiler(unloggable: "Safe", loggable: "")

        // Act
        let result = try await check(compiler, table: "Wrap Missing\n")

        // Assert
        #expect(result.status == 1)
        #expect(result.standardError.contains("check-unloggable: Wrap.Missing failed for an unexpected reason"))
        #expect(result.standardError.contains("cannot find type 'Missing' in scope"))
    }

    /// A table row naming a module that does not exist fails the check instead of counting as unloggable, even when
    /// another row passes.
    @Test func checkFailsWhenTheModuleCannotBeImported() async throws {
        // Arrange
        let compiler = try makeCompiler(unloggable: "Safe", loggable: "")

        // Act
        let result = try await check(compiler, table: "Wrap Safe\nNoSuchModule Safe\n")

        // Assert
        #expect(result.status == 1)
        #expect(result.standardError.contains("check-unloggable: Wrap.Safe is unloggable"))
        #expect(result.standardError.contains("check-unloggable: NoSuchModule.Safe failed for an unexpected reason"))
    }

    /// Runs the script from a checkout folder named like a worktree or a dotted clone, with no `--package-name`.
    ///
    /// SwiftPM turns every character outside `[a-z0-9_]` of the lower-cased folder name into `_`, and the script
    /// has to derive the same `-package-name` or `package` types stop being visible to its snippets: every compiler
    /// call carries the derived name.
    @Test(arguments: [
        PackageFolder(name: "Verify-Copy.v2", packageName: "verify_copy_v2"),
        PackageFolder(name: "Fabric_2.X", packageName: "fabric_2_x"),
    ])
    func checkDerivesTheSwiftPMPackageNameFromAFolderWithHyphensAndDots(folder: PackageFolder) async throws {
        // Arrange
        let compiler = try makeCompiler(unloggable: "Safe", loggable: "")
        let scripts = compiler.scratch.appending(path: "\(folder.name)/scripts", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: scripts, withIntermediateDirectories: true)
        try FileManager.default.copyItem(
            at: Tooling.script("check-unloggable.sh"), to: scripts.appending(path: "check-unloggable.sh"))
        let tableURL = compiler.scratch.appending(path: "table.txt")
        try "Wrap Safe\n".write(to: tableURL, atomically: true, encoding: .utf8)

        // Act
        let result = try await Tooling.run(
            scripts.appending(path: "check-unloggable.sh"),
            arguments: ["--table", tableURL.path(percentEncoded: false), "--modules-dir", compiler.modules.path(percentEncoded: false)],
            environment: compiler.environment)
        let calls = try calls(of: compiler)

        // Assert
        #expect(result.status == 0)
        #expect(result.standardError.contains("check-unloggable: Wrap.Safe is unloggable"))
        #expect(calls.count == 2)
        #expect(calls.allSatisfy { $0.contains(" -package-name \(folder.packageName) ") })
    }
}

/// A checkout folder name and the package name SwiftPM derives from it.
struct PackageFolder: Sendable, CustomTestStringConvertible {
    /// The folder's name.
    let name: String
    /// The name SwiftPM gives the package in that folder.
    let packageName: String

    /// The folder's name, as the case's label.
    var testDescription: String { name }
}
