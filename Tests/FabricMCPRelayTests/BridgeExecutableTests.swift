import FabricMCPRelay
import FabricTestScratch
import Foundation
import Testing

extension FabricMCPRelaySuite {
    /// The built `fabric-mcp` (target `FabricMCPBridge`) as a client starts it, in the legs that need no Mach service
    /// (AA-B9's unattended part; agent access 3.2): unattended suites may not register launchd jobs (3.10), so the
    /// exit times, the parent watch and the footprint while relaying run in the `platform` suite against the probe
    /// listener.
    @Suite struct BridgeExecutableTests {
        /// Any argument but the one optional `--claude-channel` prints the usage line and exits 64 before any lookup,
        /// with nothing on stdout.
        @Test func bridgeRefusesEveryArgumentButTheChannelFlag() throws {
            // Arrange
            let bridge = try BridgeBinary.url()
            let refused: [[String]] = [["--port", "4242"], ["--claude-channel", "--claude-channel"], ["-v"], ["--client-identity", "x"]]

            // Act
            let runs = try refused.map { try BridgeBinary.run(bridge, arguments: $0, input: Data()) }

            // Assert
            for (arguments, run) in zip(refused, runs) {
                #expect(run.status == 64, "\(arguments)")
                #expect(run.standardError == BridgeNotice.usage.bytes, "\(arguments)")
                #expect(run.standardOutput.isEmpty, "\(arguments)")
            }
        }

        /// Installed in a bundle whose agent registered no service, the bridge looks up `<that bundle's id>.mcp`,
        /// finds nothing, writes the unavailable line and exits 69, and never answers the client's line itself (only
        /// the agent writes MCP lines).
        @Test func bridgeWithoutAnAgentExitsUnavailableWithoutWritingALine() throws {
            // Arrange
            let bundle = try BridgeBinary.installInScratchBundle(identifier: "org.fabric.test.bridge.\(UUID().uuidString.lowercased())")
            let request = Data(#"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{}}"#.utf8) + Data([0x0A])

            // Act
            let standard = try BridgeBinary.run(bundle, arguments: [], input: request)
            let channel = try BridgeBinary.run(bundle, arguments: ["--claude-channel"], input: request)

            // Assert
            for run in [standard, channel] {
                #expect(run.status == 69)
                #expect(run.standardError == BridgeNotice.unavailable.bytes)
                #expect(run.standardOutput.isEmpty)
            }
        }

        /// Installed in a test copy (`FabricTestSuite`) that carries a channel's identifier, the bridge refuses before
        /// any lookup: it exits 78 with the one refusal line and writes nothing to stdout, so a test copy's bridge never
        /// reaches the real agent's service. Under its own identifier a test copy's bridge looks up its own service, and
        /// the real app's bridge under a channel's identifier is not refused. The release identifier stands for both
        /// channels here, so a run without the check could never reach the owner's development agent.
        @Test func bridgeInATestCopyUnderAChannelIdentifierRefusesBeforeAnyLookup() throws {
            // Arrange
            let refused = try BridgeBinary.installInScratchBundle(identifier: "app.fabric.mac", suite: "gui")
            let own = try BridgeBinary.installInScratchBundle(identifier: "org.fabric.test.bridge.\(UUID().uuidString.lowercased())", suite: "gui")
            let request = Data(#"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{}}"#.utf8) + Data([0x0A])

            // Act
            let refusals = try [[], ["--claude-channel"], ["--port", "1"]].map { try BridgeBinary.run(refused, arguments: $0, input: request) }
            let ownRun = try BridgeBinary.run(own, arguments: [], input: request)

            // Assert
            for run in refusals {
                #expect(run.status == 78)
                #expect(
                    String(decoding: run.standardError, as: UTF8.self)
                        == "fabric: refused to start: a test copy carries the release channel's bundle identifier, which would reach the real agent\n")
                #expect(run.standardOutput.isEmpty)
            }
            #expect(ownRun.status == 69)
            #expect(ownRun.standardError == BridgeNotice.unavailable.bytes)
        }
    }
}

/// The built bridge executable and how a test runs it.
enum BridgeBinary {
    /// The bridge was not built beside the test bundle.
    struct Missing: Error {
        /// Where it was looked for.
        let path: String
    }

    /// What one run produced.
    struct Run {
        /// Exit status.
        let status: Int32
        /// Everything on stdout.
        let standardOutput: Data
        /// Everything on stderr.
        let standardError: Data
    }

    /// `FabricMCPBridge` in the build products folder that holds this test bundle.
    static func url() throws -> URL {
        let candidate = Bundle(for: Marker.self).bundleURL.deletingLastPathComponent()
            .appending(path: "FabricMCPBridge", directoryHint: .notDirectory)
        guard FileManager.default.isExecutableFile(atPath: candidate.path(percentEncoded: false)) else {
            throw Missing(path: candidate.path(percentEncoded: false))
        }
        return candidate
    }

    /// A copy of the bridge at `<scratch>/Probe.app/Contents/Helpers/fabric-mcp`, the bundle's `Info.plist` naming
    /// `identifier` and, when `suite` is given, carrying `FabricTestSuite`, so the bridge looks up `<identifier>.mcp` as
    /// it does in a real bundle.
    static func installInScratchBundle(identifier: String, suite: String? = nil) throws -> URL {
        let contents = try TestScratch.newFolder(named: "bridge-bundle").appending(path: "Probe.app/Contents", directoryHint: .isDirectory)
        let helpers = contents.appending(path: "Helpers", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: helpers, withIntermediateDirectories: true)
        var plist = ["CFBundleIdentifier": identifier, "CFBundlePackageType": "APPL"]
        if let suite {
            plist["FabricTestSuite"] = suite
        }
        let info = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        try info.write(to: contents.appending(path: "Info.plist", directoryHint: .notDirectory))
        let helper = helpers.appending(path: "fabric-mcp", directoryHint: .notDirectory)
        try FileManager.default.copyItem(at: try url(), to: helper)
        return helper
    }

    /// Runs `executable` with `arguments`, writes `input` to its stdin and closes it, and waits for its exit.
    /// Output goes through files, so a chatty child can never fill a pipe and block.
    static func run(_ executable: URL, arguments: [String], input: Data) throws -> Run {
        let folder = try TestScratch.newFolder(named: "bridge-run")
        let outputURL = folder.appending(path: "stdout")
        let errorURL = folder.appending(path: "stderr")
        FileManager.default.createFile(atPath: outputURL.path(percentEncoded: false), contents: nil)
        FileManager.default.createFile(atPath: errorURL.path(percentEncoded: false), contents: nil)
        let output = try FileHandle(forWritingTo: outputURL)
        let error = try FileHandle(forWritingTo: errorURL)
        let stdin = Pipe()
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        process.standardInput = stdin
        process.standardOutput = output
        process.standardError = error
        try process.run()
        try stdin.fileHandleForWriting.write(contentsOf: input)
        try stdin.fileHandleForWriting.close()
        process.waitUntilExit()
        try output.close()
        try error.close()
        return Run(status: process.terminationStatus, standardOutput: try Data(contentsOf: outputURL), standardError: try Data(contentsOf: errorURL))
    }

    /// A class of this target, so `Bundle(for:)` names the test bundle.
    private final class Marker {}
}
