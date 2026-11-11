import FabricCore
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing

/// The opt-in `keychain` suite (EI 4.2, K11 to K13): the login keychain itself, written only by the signed
/// bundle launched through LaunchServices, never by this shell-launched test process. Runs only under
/// `scripts/test.sh keychain --opt-in` with the owner present; every item lives under `app.fabric.test.<run>`
/// and is deleted at the end. It is skipped whenever the run asks for the built-in display
/// (`FABRIC_WINDOW_SCREEN=builtin`, which the machine queue sets), with one display or more: its self-tests read and
/// write the login keychain, where macOS may show a Keychain dialog, a modal window that comes forward where macOS
/// chooses and takes the person's focus (the platform suite's custody checks skip for the same reason;
/// `FocusSourceTests`, FabricToolingTests).
@Suite(
    .serialized, .enabled(if: ProcessInfo.processInfo.environment["FABRIC_OPT_IN_SUITE"] == "keychain"),
    .enabled(
        "skipped(takesFocus): the keychain suite reads and writes the login keychain, where a Keychain dialog may come forward, and the run asks for the built-in display"
    ) { WindowScreenRequest.allowsActivation(ProcessInfo.processInfo.environment) },
    .scratchDirectory)
struct KeychainSuiteTests {
    /// An item the signed bundle created is read silently after a rebuild and re-sign with the same Apple
    /// Development identity: the read answers `present` within the background deadline, so no access dialog
    /// was shown (K11, K12; a dialog would answer `unavailable:interactionRequired` after 2 s).
    @Test func signedRebuildReadsSealingKeyWithoutDialog() async throws {
        // Arrange
        let run = "rebuild-" + UUID().uuidString.lowercased()
        let first = try SignedBundle.assemble()
        let created = try SignedBundle.selfTest(first, case: "create", run: run)

        // Act
        let rebuilt = try SignedBundle.assemble()
        let read = try SignedBundle.selfTest(rebuilt, case: "read", run: run)
        let cleanup = try SignedBundle.selfTest(rebuilt, case: "cleanup", run: run)

        // Assert
        #expect(created["outcome"] == "status:0")
        #expect(read["outcome"] == "present:watermark=0")
        #expect((Double(read["milliseconds"] ?? "") ?? .infinity) < 2_000)
        #expect(cleanup["outcome"] == "status:0")
    }

    /// One Keychain watermark write of the custody mirror, measured fifty times in the signed bundle against
    /// the real login keychain (EI 4.5): every write lands, and p50 and p99 are recorded beside the baselines
    /// in the run directory.
    @Test func custodyMirrorWriteLatency() async throws {
        // Arrange
        let run = "latency-" + UUID().uuidString.lowercased()
        let bundle = try SignedBundle.assemble()
        let created = try SignedBundle.selfTest(bundle, case: "create", run: run)

        // Act
        let latency = try SignedBundle.selfTest(bundle, case: "mirror-latency", run: run)
        let cleanup = try SignedBundle.selfTest(bundle, case: "cleanup", run: run)
        try SignedBundle.record(latency, as: "custodyMirrorWriteLatency")

        // Assert
        #expect(created["outcome"] == "status:0")
        #expect(latency["outcome"] == "written")
        #expect((Double(latency["p50Microseconds"] ?? "") ?? -1) > 0)
        #expect((Double(latency["p99Microseconds"] ?? "") ?? -1) >= (Double(latency["p50Microseconds"] ?? "") ?? .infinity))
        #expect(cleanup["outcome"] == "status:0")
    }
}

/// The signed bundle of the keychain suite and its self-test launches.
enum SignedBundle {
    /// The repository root.
    static let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent()

    /// Assembles and signs the keychain-suite bundle with the owner's Apple Development identity
    /// (`scripts/bundle.sh assemble --suite keychain`) and returns its location.
    static func assemble() throws -> URL {
        let output = try TestScratch.newFolder(named: "account")
        try launch(
            root.appending(path: "scripts/bundle.sh"),
            ["assemble", "--suite", "keychain", "--configuration", "debug", "--output", output.path(percentEncoded: false)])
        return output.appending(path: "Fabric.app", directoryHint: .isDirectory)
    }

    /// Launches the bundle through LaunchServices with `--self-test keychain <case> <run> <result>`, never activated
    /// (`open -g`), and returns the result lines as a dictionary.
    static func selfTest(_ bundle: URL, case name: String, run: String) throws -> [String: String] {
        let result = try TestScratch.newFolder(named: "account").appending(path: "result.txt")
        try launch(
            URL(filePath: "/usr/bin/open"),
            ["-g", "-n", "-W", bundle.path(percentEncoded: false), "--args", "--self-test", "keychain", name, run,
             result.path(percentEncoded: false)])
        let text = try String(contentsOf: result, encoding: .utf8)
        return Dictionary(
            text.split(separator: "\n").compactMap { line -> (String, String)? in
                guard let split = line.firstIndex(of: "=") else {
                    return nil
                }
                return (String(line[..<split]), String(line[line.index(after: split)...]))
            }, uniquingKeysWith: { _, last in last })
    }

    /// Writes a measurement into the run directory of `scripts/test.sh`.
    static func record(_ values: [String: String], as name: String) throws {
        let folder = try ProcessInfo.processInfo.environment["FABRIC_RUN_DIR"].map { URL(filePath: $0) }
            ?? TestScratch.newFolder(named: "account")
        let lines = values.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }
        try lines.joined(separator: "\n").write(to: folder.appending(path: name + ".txt"), atomically: true, encoding: .utf8)
    }

    /// Runs `executable` with `arguments` and throws unless it exits 0. The child's `TMPDIR` is a new folder of
    /// the calling test's scratch scope: `scripts/bundle.sh` makes its work folder with `mktemp` in `TMPDIR` and
    /// runs `swift build`, which leaves `TemporaryDirectory.*` folders and lock files there, and the test process's
    /// own `TMPDIR` is the per-user temporary folder outside `scripts/test.sh`, which would keep them for good
    /// (and the work folder, too, when the test is killed). The scope deletes the folder, and the facility's next
    /// sweep does so after a kill.
    static func launch(_ executable: URL, _ arguments: [String]) throws {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        process.currentDirectoryURL = root
        let temporaryFolder = try TestScratch.newFolder(named: "bundle-tmp")
        process.environment = ProcessInfo.processInfo.environment
            .merging(["TMPDIR": temporaryFolder.path(percentEncoded: false)]) { _, new in new }
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw SignedBundleError.exited(executable.lastPathComponent, process.terminationStatus)
        }
    }
}

/// A step of the keychain suite that failed.
enum SignedBundleError: Error {
    /// A tool exited with this status.
    case exited(String, Int32)
}
