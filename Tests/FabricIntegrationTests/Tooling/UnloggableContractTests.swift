import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Synchronization
import Testing

/// `scripts/check-unloggable.sh` against the real Swift compiler (BB 7.3, F14): the one test that the compiler's own
/// diagnostics still read the way the script classifies them. FabricToolingTests check the script's classification
/// against a stand-in `swiftc` that prints the diagnostics this test pins; if a toolchain rewords them, this test fails
/// while the stand-in ones would keep passing.
@Suite(.scratchDirectory)
struct UnloggableContractTests {
    /// One run over a compiled fixture module classifies each kind of row the way the compiler's diagnostics say: a
    /// type without a string conversion is unloggable, one that gained `CustomStringConvertible` compiles inside a
    /// logger, and a missing type or a missing module fails for an unexpected reason; any of the last three fails the
    /// check.
    @Test func realCompilerDiagnosticsReadAsTheScriptClassifiesThem() async throws {
        // Arrange
        let folder = try TestScratch.newFolder(named: "unloggable")
        let source = folder.appending(path: "Wrap.swift")
        try """
            package struct Safe: CustomReflectable {
                package var customMirror: Mirror { Mirror(self, children: []) }
            }
            package struct Leaky: CustomStringConvertible {
                package var description: String { "leaked" }
            }
            """.write(to: source, atomically: true, encoding: .utf8)
        let table = folder.appending(path: "table.txt")
        try "Wrap Safe Leaky Missing\nNoSuchModule Safe\n".write(to: table, atomically: true, encoding: .utf8)
        let temporary = try TestScratch.newFolder(named: "tmp").path(percentEncoded: false)
        let built = try await ContractChild.run(
            URL(filePath: "/usr/bin/env"),
            arguments: [
                "swiftc", "-emit-module", "-module-name", "Wrap", "-package-name", "fixture", "-swift-version", "6",
                "-parse-as-library", "-emit-module-path", folder.appending(path: "Wrap.swiftmodule").path(percentEncoded: false),
                source.path(percentEncoded: false), "-c", "-o", "/dev/null",
            ],
            temporaryFolder: temporary)

        // Act
        let result = try await ContractChild.run(
            ContractChild.repositoryRoot.appending(path: "scripts/check-unloggable.sh"),
            arguments: [
                "--table", table.path(percentEncoded: false), "--modules-dir", folder.path(percentEncoded: false),
                "--package-name", "fixture",
            ],
            temporaryFolder: temporary)

        // Assert
        #expect(built.status == 0, "\(built.standardError)")
        #expect(result.status == 1)
        #expect(result.standardError.contains("check-unloggable: Wrap.Safe is unloggable"))
        #expect(result.standardError.contains("check-unloggable: Wrap.Leaky compiles inside a logger"))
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
