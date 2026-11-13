import FabricTestScratchTesting
import Foundation
import Testing

/// `scripts/check-unloggable.sh`'s classification of what the compiler says about each wrapper, against a stand-in
/// `swiftc` that answers the way the compiler does (FabricIntegrationTests' `UnloggableContractTests` holds the real
/// compiler to the same wording): a type that needs a string conversion it lacks, in an os.Logger call and through the
/// `Log` facade alike, is unloggable; one that compiles inside either fails the check, and any other compile error fails
/// it as an unexpected reason.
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
        /// The environment of a run: the stand-in first on `PATH`, the modules it knows (the table's `Wrap` and the
        /// facade's FabricCore), the types it reports as unloggable (missing the conformance in both loggers), as
        /// loggable (compiling in both) and as loggable through the facade only; any other type is missing from its
        /// module.
        let environment: [String: String]
    }

    /// Writes the stand-in `swiftc`, which answers one `-typecheck` run over several files the way the compiler does: it
    /// logs its arguments; when a file imports a module outside `FAKE_SWIFTC_MODULES` (`os` aside) it answers
    /// `no such module` on that import line and stops before checking anything else; otherwise it reads each file line
    /// by line. A `func log<N>(_ value: <Type>) {` line names the type of the lines after it, and answers
    /// `cannot find type` for a type of none of its lists. In that function a line that logs through `Logger(` answers
    /// os.Logger's `requires that '<Type>' conform to` for a type of `FAKE_SWIFTC_UNLOGGABLE` or
    /// `FAKE_SWIFTC_FACADE_LOGGABLE`, and a line that logs through `Log.platform.debug(` answers the facade's for a type
    /// of `FAKE_SWIFTC_UNLOGGABLE` only; a type of `FAKE_SWIFTC_LOGGABLE` gets nothing on either. The public snippet's
    /// `.public` line answers the facade's `requires that 'Described' conform to 'PublicLogValue'` unless
    /// `FAKE_SWIFTC_PUBLIC_LOGGABLE` is set. Every diagnostic starts with the file name as passed, as the compiler's do.
    private func makeCompiler(unloggable: String, loggable: String, facadeLoggable: String = "", publicLoggable: Bool = false) throws -> Compiler {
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
            files=()
            for argument; do
                case "$argument" in *.swift) files+=("$argument") ;; esac
            done
            listed() {
                case " $1 " in *" $2 "*) return 0 ;; esac
                return 1
            }
            missing=0
            for file in "${files[@]}"; do
                number=0
                while IFS= read -r text; do
                    number=$((number + 1))
                    module="$(echo "$text" | sed -n 's/^import //p')"
                    [[ -z "$module" || "$module" == os ]] && continue
                    listed "$FAKE_SWIFTC_MODULES" "$module" && continue
                    echo "$file:$number:8: error: no such module '$module'"
                    missing=1
                done < "$file"
            done
            [[ $missing == 1 ]] && exit 1
            status=0
            for file in "${files[@]}"; do
                number=0
                type=""
                while IFS= read -r text; do
                    number=$((number + 1))
                    if [[ "$file" == public.swift && "$text" == *"privacy: .public)"* && -z "$FAKE_SWIFTC_PUBLIC_LOGGABLE" ]]; then
                        echo "$file:$number:26: error: instance method 'appendInterpolation(_:privacy:)' requires that 'Described' conform to 'PublicLogValue'"
                        status=1
                    fi
                    case "$text" in
                        func\ *)
                            type="$(echo "$text" | sed -n 's/^func log[0-9]*(_ value: \(.*\)) {$/\1/p')"
                            [[ -z "$type" ]] && continue
                            listed "$FAKE_SWIFTC_UNLOGGABLE $FAKE_SWIFTC_LOGGABLE $FAKE_SWIFTC_FACADE_LOGGABLE" "$type" && continue
                            echo "$file:$number:20: error: cannot find type '$type' in scope"
                            type=""
                            status=1 ;;
                        *"Logger("*)
                            [[ -z "$type" ]] && continue
                            if listed "$FAKE_SWIFTC_UNLOGGABLE $FAKE_SWIFTC_FACADE_LOGGABLE" "$type"; then
                                echo "$file:$number:61: error: instance method 'appendInterpolation(_:align:privacy:)' requires that '$type' conform to 'CustomStringConvertible'"
                                status=1
                            fi ;;
                        *"Log.platform.debug("*)
                            [[ -z "$type" ]] && continue
                            if listed "$FAKE_SWIFTC_UNLOGGABLE" "$type"; then
                                echo "$file:$number:26: error: instance method 'appendInterpolation(_:privacy:)' requires that '$type' conform to 'CustomStringConvertible'"
                                status=1
                            fi ;;
                    esac
                done < "$file"
            done
            exit $status

            """#.write(to: swiftc, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: swiftc.path(percentEncoded: false))
        let path = "\(bin.path(percentEncoded: false)):\(ProcessInfo.processInfo.environment["PATH"] ?? "/usr/bin:/bin")"
        return Compiler(
            scratch: scratch, modules: modules, log: log,
            environment: [
                "PATH": path, "SWIFTC_LOG": log.path(percentEncoded: false), "FAKE_SWIFTC_MODULES": "Wrap FabricCore",
                "FAKE_SWIFTC_UNLOGGABLE": unloggable, "FAKE_SWIFTC_LOGGABLE": loggable, "FAKE_SWIFTC_FACADE_LOGGABLE": facadeLoggable,
                "FAKE_SWIFTC_PUBLIC_LOGGABLE": publicLoggable ? "1" : "",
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

    /// A wrapper without a string conversion is rejected inside an os.Logger interpolation and through the `Log` facade,
    /// which is what the check requires; one compiler run with the script's flags, told to check every file whatever
    /// errors an earlier one has, type-checks the control snippet and the module's file.
    @Test func checkPassesWhenTheWrapperFailsToCompileInALogger() async throws {
        // Arrange
        let compiler = try makeCompiler(unloggable: "Safe", loggable: "")
        let modules = compiler.modules.resolvingSymlinksInPath().path(percentEncoded: false)
        let flags = "-typecheck -swift-version 6 -package-name fixture -I \(modules.hasSuffix("/") ? String(modules.dropLast()) : modules) "

        // Act
        let result = try await check(compiler, table: "Wrap Safe\n")
        let calls = try calls(of: compiler)

        // Assert
        #expect(result.status == 0)
        #expect(result.standardError.contains("check-unloggable: Wrap.Safe is unloggable"))
        #expect(calls.count == 1)
        #expect(calls.first?.hasPrefix(flags) == true)
        #expect(calls.first?.contains(" -continue-building-after-errors ") == true)
        #expect(calls.first?.hasSuffix(" control.swift module-Wrap.swift") == true)
    }

    /// A type that is not marked `PublicLogValue` and still compiles in a `.public` interpolation of `Log` fails the
    /// check, whatever the wrappers do: the facade's general overload has lost its `.public` (requirement 8).
    @Test func checkFailsWhenAnUnmarkedTypeCompilesInAPublicInterpolation() async throws {
        // Arrange
        let compiler = try makeCompiler(unloggable: "Safe", loggable: "", publicLoggable: true)

        // Act
        let result = try await check(compiler, table: "Wrap Safe\n")

        // Assert
        #expect(result.status == 1)
        #expect(result.standardError.contains("check-unloggable: Wrap.Safe is unloggable"))
        #expect(result.standardError.contains("check-unloggable: a type not marked PublicLogValue compiles in a .public interpolation of Log"))
    }

    /// A wrapper that gained `CustomStringConvertible` compiles inside a logger and fails the check, while its
    /// neighbours on the same row, checked in the same compiler run, are still judged unloggable.
    @Test func checkFailsWhenAWrapperCompilesInALogger() async throws {
        // Arrange
        let compiler = try makeCompiler(unloggable: "Safe Sealed", loggable: "Leaky")

        // Act
        let result = try await check(compiler, table: "Wrap Safe Leaky Sealed\n")
        let calls = try calls(of: compiler)

        // Assert
        #expect(result.status == 1)
        #expect(result.standardError.contains("check-unloggable: Wrap.Sealed is unloggable"))
        #expect(calls.count == 1)
        #expect(result.standardError.contains("check-unloggable: Wrap.Safe is unloggable"))
        #expect(result.standardError.contains("check-unloggable: Wrap.Leaky compiles inside a logger"))
        #expect(result.standardError.contains("check-unloggable: Wrap.Leaky compiles inside Log"))
    }

    /// A wrapper that os.Logger still refuses but the `Log` facade, the path every Fabric call site takes, accepts (an
    /// overload added to `LogInterpolation` that takes any value) fails the check and is not judged unloggable, while
    /// its neighbour on the row still is.
    @Test func checkFailsWhenAWrapperFailsInALoggerButCompilesThroughTheFacade() async throws {
        // Arrange
        let compiler = try makeCompiler(unloggable: "Safe", loggable: "", facadeLoggable: "Open")

        // Act
        let result = try await check(compiler, table: "Wrap Safe Open\n")

        // Assert
        #expect(result.status == 1)
        #expect(result.standardError.contains("check-unloggable: Wrap.Safe is unloggable"))
        #expect(result.standardError.contains("check-unloggable: Wrap.Open compiles inside Log"))
        #expect(!result.standardError.contains("check-unloggable: Wrap.Open is unloggable"))
        #expect(!result.standardError.contains("check-unloggable: Wrap.Open compiles inside a logger"))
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
    /// another row passes: the compiler stops at the missing import, so the script checks the other modules again in
    /// a second run without that module's file.
    @Test func checkFailsWhenTheModuleCannotBeImported() async throws {
        // Arrange
        let compiler = try makeCompiler(unloggable: "Safe", loggable: "")

        // Act
        let result = try await check(compiler, table: "Wrap Safe\nNoSuchModule Safe\n")
        let calls = try calls(of: compiler)

        // Assert
        #expect(result.status == 1)
        #expect(result.standardError.contains("check-unloggable: Wrap.Safe is unloggable"))
        #expect(result.standardError.contains("check-unloggable: NoSuchModule.Safe failed for an unexpected reason"))
        #expect(result.standardError.contains("no such module 'NoSuchModule'"))
        #expect(calls.count == 2)
        #expect(calls.first?.hasSuffix(" control.swift module-Wrap.swift module-NoSuchModule.swift") == true)
        #expect(calls.last?.hasSuffix(" control.swift module-Wrap.swift") == true)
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
        #expect(calls.count == 1)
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
