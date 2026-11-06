import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Synchronization
import Testing

/// `scripts/check-unloggable.sh` against the real Swift compiler (BB 7.3, F14): the one test that the compiler's own
/// diagnostics, for an os.Logger call and for FabricCore's `Log` facade, still read the way the script classifies them.
/// FabricToolingTests check the script's classification against a stand-in `swiftc` that prints the diagnostics this
/// test pins; if a toolchain rewords them, or the facade's interpolation changes its wording, this test fails while the
/// stand-in ones would keep passing.
@Suite(.scratchDirectory)
struct UnloggableContractTests {
    /// Compiles a fixture module named `name` from `source` into `folder` with the real compiler.
    private func buildFixture(_ name: String, source: String, in folder: URL, temporary: String) async throws -> ContractChild.Result {
        let file = folder.appending(path: "\(name).swift")
        try source.write(to: file, atomically: true, encoding: .utf8)
        return try await ContractChild.run(
            URL(filePath: "/usr/bin/env"),
            arguments: [
                "swiftc", "-emit-module", "-module-name", name, "-swift-version", "6", "-parse-as-library", "-emit-module-path",
                folder.appending(path: "\(name).swiftmodule").path(percentEncoded: false), file.path(percentEncoded: false), "-c", "-o",
                "/dev/null",
            ],
            temporaryFolder: temporary)
    }

    /// One run over two compiled fixture modules and the test build's FabricCore classifies each kind of row the way the
    /// compiler's diagnostics say: a type without a string conversion is unloggable, since both its os.Logger line and
    /// its `Log` line fail with the missing conformance; one that gained `CustomStringConvertible` compiles inside a
    /// logger and inside `Log`; a missing type or a missing module fails for an unexpected reason; any of the last
    /// three fails the check. The second module's file comes after the first's, whose errors would end an ordinary
    /// compiler run, and is still judged. The snippets see FabricCore's `package` facade under the package name the
    /// script derives from the checkout, so the control compiles.
    @Test func realCompilerDiagnosticsReadAsTheScriptClassifiesThem() async throws {
        // Arrange
        let folder = try TestScratch.newFolder(named: "unloggable")
        let temporary = try TestScratch.newFolder(named: "tmp").path(percentEncoded: false)
        let wrap = try await buildFixture(
            "Wrap",
            source: """
                public struct Safe: CustomReflectable {
                    public var customMirror: Mirror { Mirror(self, children: []) }
                }
                public struct Leaky: CustomStringConvertible {
                    public var description: String { "leaked" }
                }
                """, in: folder, temporary: temporary)
        let second = try await buildFixture(
            "Second", source: "public struct Sealed: Sendable {}\n", in: folder, temporary: temporary)
        let table = folder.appending(path: "table.txt")
        try "Wrap Safe Leaky Missing\nSecond Sealed\nNoSuchModule Safe\n".write(to: table, atomically: true, encoding: .utf8)

        // Act
        let result = try await ContractChild.run(
            ContractChild.repositoryRoot.appending(path: "scripts/check-unloggable.sh"),
            arguments: [
                "--table", table.path(percentEncoded: false), "--modules-dir", folder.path(percentEncoded: false), "--modules-dir",
                ContractChild.buildProducts.path(percentEncoded: false),
            ],
            temporaryFolder: temporary)

        // Assert
        #expect(wrap.status == 0, "\(wrap.standardError)")
        #expect(second.status == 0, "\(second.standardError)")
        #expect(result.status == 1)
        #expect(!result.standardError.contains("the control snippet does not compile"), "\(result.standardError)")
        #expect(result.standardError.contains("check-unloggable: Wrap.Safe is unloggable"))
        #expect(result.standardError.contains("check-unloggable: Second.Sealed is unloggable"))
        #expect(result.standardError.contains("check-unloggable: Wrap.Leaky compiles inside a logger"))
        #expect(result.standardError.contains("check-unloggable: Wrap.Leaky compiles inside Log"))
        #expect(result.standardError.contains("check-unloggable: Wrap.Missing failed for an unexpected reason"))
        #expect(result.standardError.contains("cannot find type 'Missing' in scope"))
        #expect(result.standardError.contains("check-unloggable: NoSuchModule.Safe failed for an unexpected reason"))
        #expect(result.standardError.contains("no such module 'NoSuchModule'"))
    }
}

/// The child processes of the contract test, awaited without holding a thread of the cooperative pool.
private enum ContractChild {
    /// The repository root, four levels above this file (`Tests/FabricIntegrationTests/Tooling/`).
    static let repositoryRoot: URL = URL(filePath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()

    /// The build products folder of this test run, which holds the compiled FabricCore module the snippets import: the
    /// folder of the test bundle SwiftPM's runner names with `--test-bundle-path`, else the default `.build/debug`.
    static var buildProducts: URL {
        let arguments = ProcessInfo.processInfo.arguments
        let binary = arguments.firstIndex(of: "--test-bundle-path").flatMap { index in
            index + 1 < arguments.count ? URL(filePath: arguments[index + 1]) : nil
        }
        let bundle = binary.flatMap { binary in
            sequence(first: binary) { $0.deletingLastPathComponent() }.prefix(6).first { $0.pathExtension == "xctest" }
        }
        return bundle?.deletingLastPathComponent() ?? repositoryRoot.appending(path: ".build/debug", directoryHint: .isDirectory)
    }

    /// What a finished child produced.
    struct Result: Sendable {
        /// The exit status.
        let status: Int32
        /// Everything the child wrote to standard error.
        let standardError: String
    }

    /// Runs `executable` to completion with `TMPDIR` set to `temporaryFolder` (the script makes its work folder there),
    /// its standard output discarded and its standard error collected in a file, so a chatty child never blocks.
    static func run(_ executable: URL, arguments: [String], temporaryFolder: String) async throws -> Result {
        let errorFile = try TestScratch.newFolder(named: "stderr").appending(path: "stderr")
        guard FileManager.default.createFile(atPath: errorFile.path(percentEncoded: false), contents: nil) else {
            throw ContractFailure.cannotCreate(errorFile.path(percentEncoded: false))
        }
        let errors = try FileHandle(forWritingTo: errorFile)
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        process.environment = ProcessInfo.processInfo.environment.merging(["TMPDIR": temporaryFolder]) { _, new in new }
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = errors
        let exit = ContractExit()
        process.terminationHandler = { _ in exit.signal() }
        try process.run()
        await exit.wait()
        try errors.close()
        return Result(
            status: process.terminationStatus, standardError: try String(contentsOf: errorFile, encoding: .utf8))
    }
}

/// Why the contract test could not run a child.
private enum ContractFailure: Error {
    /// The file for the child's standard error could not be created.
    case cannotCreate(String)
}

/// The exit of one child, which its termination handler signals and the test awaits; a signal that comes before the
/// wait is kept for it.
private final class ContractExit: Sendable {
    /// Where the exit stands.
    private enum State {
        /// The child runs and nobody waits yet.
        case running
        /// The test waits for the exit.
        case awaited(CheckedContinuation<Void, Never>)
        /// The child exited.
        case exited
    }

    /// The state, shared by the handler's thread and the waiting test.
    private let state = Mutex(State.running)

    /// Records the exit and resumes the waiting test, if any.
    func signal() {
        let waiting = state.withLock { current -> CheckedContinuation<Void, Never>? in
            defer { current = .exited }
            if case .awaited(let continuation) = current {
                return continuation
            }
            return nil
        }
        waiting?.resume()
    }

    /// Returns once the child exited.
    func wait() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let exited = state.withLock { current -> Bool in
                if case .exited = current {
                    return true
                }
                current = .awaited(continuation)
                return false
            }
            if exited {
                continuation.resume()
            }
        }
    }
}
