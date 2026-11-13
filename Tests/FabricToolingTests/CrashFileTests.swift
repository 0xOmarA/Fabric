import FabricTestScratchTesting
import Foundation
import Testing

/// The test copy's crash file (`Sources/FabricCrashFile`, backbone 1.6.1), compiled here into a small program with the
/// same source: a fatal signal writes the crashing frame and the stack to `crash-<role>-<pid>.txt` in
/// `FABRIC_DATA_ROOT` and to standard error, and ends the process with 96 plus the signal, so it never dies of the signal
/// and macOS makes no crash report of it (the report is what puts the Problem Reporter window on screen). Compiled
/// without `DEBUG`, as a release build compiles it, the file holds no handler, no installer and no text of its own.
@Suite(.scratchDirectory)
struct CrashFileTests {
    /// The program: installs the crash file, then fails as its argument says, in a function of its own that the account
    /// must name.
    private static let program = """
        #include <pthread.h>
        #include <signal.h>
        #include <stdlib.h>
        #include <string.h>
        #include "FabricCrashFile.h"

        __attribute__((noinline)) void plantedCrashFrame(const char *how) {
            if (strcmp(how, "trap") == 0) {
                __builtin_trap();
            } else if (strcmp(how, "blocked") == 0) {
                sigset_t trap;
                sigemptyset(&trap);
                sigaddset(&trap, SIGTRAP);
                pthread_sigmask(SIG_BLOCK, &trap, NULL);
                fabric_crash_file_trap();
            } else if (strcmp(how, "segv") == 0) {
                volatile int *nowhere = (volatile int *)16;
                *nowhere = 1;
            } else {
                abort();
            }
        }

        int main(int argc, char **argv) {
            if (fabric_crash_file_install() != 0) {
                return 3;
            }
            plantedCrashFrame(argv[1]);
            return 0;
        }
        """

    /// A trap, the crash point trap on a thread that blocks `SIGTRAP` (as a Swift concurrency thread blocks most
    /// signals), a bad access and an abort each end the program with 96 plus the signal, and leave one account in the
    /// data root that names the signal, the role, the process and the planted frame; standard error carries the same
    /// account. The agent role is named from its launch argument.
    @Test func eachFatalSignalLeavesAnAccountAndAnExitStatusOfItsOwn() async throws {
        // Arrange
        let folder = try Tooling.makeScratchDirectory()
        let program = try await Self.compile(in: folder, debug: true)
        let cases: [(how: String, signal: String, number: Int32, role: String, arguments: [String])] = [
            ("trap", "SIGTRAP", 5, "app", []), ("blocked", "SIGTRAP", 5, "app", []), ("segv", "SIGSEGV", 11, "app", []),
            ("abort", "SIGABRT", 6, "agent", ["--fabric-role=agent"]),
        ]

        // Act
        var outcomes: [(status: Int32, files: [String], account: String, standardError: String)] = []
        for entry in cases {
            let root = folder.appending(path: "root-\(entry.how)", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            let result = try await Tooling.run(
                program, arguments: [entry.how] + entry.arguments, environment: ["FABRIC_DATA_ROOT": root.path(percentEncoded: false)])
            let files = try FileManager.default.contentsOfDirectory(atPath: root.path(percentEncoded: false)).sorted()
            let account = try files.first.map { try String(contentsOf: root.appending(path: $0), encoding: .utf8) } ?? ""
            outcomes.append((result.status, files, account, result.standardError))
        }

        // Assert
        #expect(outcomes.map(\.status) == cases.map { 96 + $0.number })
        for (outcome, entry) in zip(outcomes, cases) {
            #expect(outcome.files.count == 1)
            #expect(outcome.files.first?.hasPrefix("crash-\(entry.role)-") == true, "\(outcome.files)")
            #expect(outcome.account.hasPrefix("fabric test crash: \(entry.signal) (signal \(entry.number)) in the \(entry.role) role, pid "), "\(outcome.account)")
            #expect(outcome.account.contains("plantedCrashFrame"), "\(outcome.account)")
            #expect(outcome.account.contains("\nimage 0x"), "\(outcome.account)")
            #expect(outcome.account.hasSuffix("end of stack\n"), "\(outcome.account)")
            #expect(outcome.standardError.contains(outcome.account), "\(outcome.standardError)")
        }
    }

    /// Compiled as a release build compiles it, the file defines no symbol and holds none of the account's text, so the
    /// owner's app crashes as macOS crashes any app.
    @Test func aReleaseBuildHoldsNoHandler() async throws {
        // Arrange
        let folder = try Tooling.makeScratchDirectory()
        let object = folder.appending(path: "release.o")
        let source = Tooling.repositoryRoot.appending(path: "Sources/FabricCrashFile/FabricCrashFile.c").path(percentEncoded: false)
        let include = Tooling.repositoryRoot.appending(path: "Sources/FabricCrashFile/include").path(percentEncoded: false)

        // Act
        let compiled = try await Tooling.run(
            URL(filePath: "/usr/bin/xcrun"), arguments: ["clang", "-c", "-O2", "-I", include, source, "-o", object.path(percentEncoded: false)])
        let symbols = try await Tooling.run(URL(filePath: "/usr/bin/nm"), arguments: ["-a", object.path(percentEncoded: false)])
        let bytes = try Data(contentsOf: object)

        // Assert
        #expect(compiled.status == 0, "\(compiled.standardError)")
        #expect(!symbols.standardOutput.contains("crash"), "\(symbols.standardOutput)")
        #expect(bytes.range(of: Data("fabric test crash".utf8)) == nil)
    }

    /// The program, compiled with the crash file's source, as a debug build (`DEBUG=1`) or a release build.
    private static func compile(in folder: URL, debug: Bool) async throws -> URL {
        let main = folder.appending(path: "main.c")
        try program.write(to: main, atomically: true, encoding: .utf8)
        let output = folder.appending(path: "crasher")
        let source = Tooling.repositoryRoot.appending(path: "Sources/FabricCrashFile/FabricCrashFile.c").path(percentEncoded: false)
        let include = Tooling.repositoryRoot.appending(path: "Sources/FabricCrashFile/include").path(percentEncoded: false)
        let result = try await Tooling.run(
            URL(filePath: "/usr/bin/xcrun"),
            arguments: ["clang", "-O0", "-g"] + (debug ? ["-DDEBUG=1"] : []) + ["-I", include, source, main.path(percentEncoded: false), "-o", output.path(percentEncoded: false)])
        #expect(result.status == 0, "\(result.standardError)")
        return output
    }
}
