import CryptoKit
import FabricJSON
import FabricTestHarness
import FabricTestScratchTesting
import Foundation
import Testing

/// The protocol layer against the official MCP Python SDK through the shipped relay (agent access 17.1, PLAN W12.10):
/// `FabricHost --mcp-protocol-only` serves the protocol-only handler; the SDK starts `FabricHost --mcp-relay` as its
/// stdio server, so the shipped pump, framing and both eras of FabricMCP carry every message, and each message is
/// validated against its own revision's official schema.
@Suite(.scratchDirectory, .serialized)
struct ProtocolLayerInteropTests {
    /// The SDK through the relay to the protocol-only host in the modern era (`auto`), the 2025-11-25 handshake and the
    /// 2025-06-18 handshake: every message valid against its revision's schema, a 5 MiB request and a 4 MiB blob
    /// through the chunked relay intact, and, against a paused host, the SDK's `server/discover` probe timing out and
    /// its fallback `initialize` giving a working legacy session on the same connection. The peer gives the paused
    /// probe a zero budget: the host cannot answer before the fallback continues it, so the timeout path runs at once.
    @Test
    func sdkSpeaksToTheProtocolLayerInBothEras() async throws {
        // Arrange
        let host = try await ProtocolOnlyHostProcess.start(executable: try FabricHostBinary.url())
        let client = try await MCPClientPeer.start()
        let payloadBytes = 5 * 1024 * 1024 - 1_880
        let blobBytes = 4 * 1024 * 1024
        let expectedEcho = Self.hex(SHA256.hash(data: Data(repeating: UInt8(ascii: "x"), count: payloadBytes)))
        let expectedBlob = Self.hex(SHA256.hash(data: Data((0..<blobBytes).map { UInt8($0 % 251) })))

        // Act
        var versions: [String] = []
        var echoes: [String] = []
        var blobs: [String] = []
        for era in [MCPClientEra.auto, .legacy, .legacyJune] {
            versions.append(try await client.connect(.relay(host: host.executable, port: host.port, identity: "sdk-\(era.rawValue)"), era: era))
            #expect(try await client.listTools() == ["echo"])
            let echo = try await client.callTool("echo", payloadBytes: payloadBytes)
            echoes.append((try? echo.member("structured").decode(String.self, at: "sha256")) ?? "")
            let blob = try await client.readResource("fabric://protocol/blob/\(blobBytes)")
            blobs.append((try? blob.member("contents").elements().first?.decode(String.self, at: "sha256")) ?? "")
            try await client.disconnect()
        }
        let paused = try await client.connect(
            .relay(host: host.executable, port: host.port, identity: "sdk-paused"), era: .auto, pausing: host.processIdentifier)
        let afterFallback = try await client.callTool("echo", payloadBytes: 10)
        try await client.disconnect()
        let oracle = try await client.schemaOracle
        await client.stop()
        await host.stop()

        // Assert
        #expect(versions == ["2026-07-28", "2025-11-25", "2025-06-18"])
        #expect(echoes == Array(repeating: expectedEcho, count: 3))
        #expect(blobs == Array(repeating: expectedBlob, count: 3))
        #expect(paused == "2025-11-25")
        #expect((try? afterFallback.member("structured").decode(Int.self, at: "bytes")) == 10)
        #expect(oracle.violations.isEmpty, "\(oracle.violations)")
        #expect(oracle.checked >= 15)
    }

    /// Lower-case hex of a digest.
    private static func hex(_ digest: SHA256.Digest) -> String {
        let digits = Array("0123456789abcdef")
        return String(digest.flatMap { [digits[Int($0 >> 4)], digits[Int($0 & 0x0F)]] })
    }
}

/// The `FabricHost` executable: `FABRIC_HOST_BIN` (set by `scripts/test.sh`), else the one beside the test bundle.
enum FabricHostBinary {
    /// Why no host was found.
    struct Missing: Error {
        /// Where it was looked for.
        let path: String
    }

    /// The executable's URL.
    static func url() throws -> URL {
        if let path = ProcessInfo.processInfo.environment["FABRIC_HOST_BIN"] {
            return URL(filePath: path, directoryHint: .notDirectory)
        }
        let candidate = Bundle(for: Marker.self).bundleURL.deletingLastPathComponent().appending(path: "FabricHost", directoryHint: .notDirectory)
        guard FileManager.default.isExecutableFile(atPath: candidate.path(percentEncoded: false)) else {
            throw Missing(path: candidate.path(percentEncoded: false))
        }
        return candidate
    }

    /// A class of this target, so `Bundle(for:)` names the test bundle.
    private final class Marker {}
}
