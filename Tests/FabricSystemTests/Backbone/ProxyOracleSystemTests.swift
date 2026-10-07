import FabricCore
import FabricJSON
import FabricTestHarness
import FabricTestScratchTesting
import Foundation
import Testing

/// The fault-proxy observations the backbone system tests rest on, checked with `curl` as the client (a counterpart
/// that shares no code with Fabric): BB-A24 and BB-A33 read a cut response from the bytes the proxy logged, and BB-A22
/// needs the rooms of a `/sync` body ahead of its to-device and account-data sections.
@Suite(.serialized, .scratchDirectory)
struct ProxyOracleSystemTests {
    /// A throttled body whose client hangs up after a second is logged with the bytes the proxy handed to the
    /// connection, not with the whole payload, so a response Fabric cut can never read as delivered.
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(3)))
    func throttledBodyCutByItsClientLogsOnlyTheBytesSent() async throws {
        try await SystemScenario.with { scenario in
            // Arrange
            let versions = "/_matrix/client/versions"
            let wholeMark = try await scenario.logMark()
            _ = try CurlClient.get(scenario.proxy.url.appending(path: versions), token: nil, maxSeconds: 30)
            let whole = try await scenario.proxy.finishedLog(since: wholeMark) { $0.path == versions }
            try await scenario.proxy.addRule(.exactPath(versions), .throttle(bytesPerSecond: 50), times: 1)
            let cutMark = try await scenario.logMark()

            // Act
            let received = try CurlClient.get(scenario.proxy.url.appending(path: versions), token: nil, maxSeconds: 1)
            let cut = try await scenario.proxy.finishedLog(since: cutMark, timeout: .seconds(30)) { $0.path == versions }

            // Assert
            #expect(whole.count == 1)
            #expect(cut.count == 1)
            #expect((whole.first?.bytesOut ?? 0) > 200)
            #expect((cut.first?.bytesOut ?? 0) > 0)
            #expect((cut.first?.bytesOut ?? 0) < (whole.first?.bytesOut ?? 0) / 2)
            #expect(received.count <= (cut.first?.bytesOut ?? 0))
        }
    }

    /// The `keysFirst` rewrite moves the named top-level keys of a `/sync` body to its front and keeps the others in
    /// the server's order, so BB-A22's catch-up can be delivered with `rooms` ahead of `to_device` and `account_data`.
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(3)))
    func keysFirstRewriteMovesTheNamedSectionsToTheFrontOfASyncBody() async throws {
        try await SystemScenario.with { scenario in
            // Arrange
            let user = try await scenario.instance.registerUser(prefix: "order")
            let sync = scenario.proxy.url.appending(path: SystemSync.path).appending(queryItems: [URLQueryItem(name: "timeout", value: "0")])
            let plain = try JSONDocument.parse(try CurlClient.get(sync, token: user.accessToken, maxSeconds: 30)).root.members().map(\.key.rawValue)
            let moved = Array(plain.suffix(2).reversed())
            try await scenario.proxy.addRule(SystemSync.any, .rewrite([.keysFirst(moved)]), times: 1)

            // Act
            let rewritten = try JSONDocument.parse(try CurlClient.get(sync, token: user.accessToken, maxSeconds: 30)).root.members().map(\.key.rawValue)

            // Assert
            #expect(plain.count >= 3)
            #expect(Array(rewritten.prefix(2)) == moved)
            #expect(Array(rewritten.dropFirst(2)) == plain.filter { !moved.contains($0) })
        }
    }
}

/// `curl` as an HTTP client that shares no code with Fabric or the harness.
enum CurlClient {
    /// The body of a `GET` of `url`, with `token` as the bearer token when given; `curl` hangs up after `maxSeconds`
    /// and the bytes received until then are returned.
    static func get(_ url: URL, token: String?, maxSeconds: Int) throws -> Data {
        let curl = Process()
        curl.executableURL = URL(filePath: "/usr/bin/curl")
        curl.arguments =
            ["--silent", "--max-time", String(maxSeconds), url.absoluteString]
            + (token.map { ["--header", "Authorization: Bearer \($0)"] } ?? [])
        let pipe = Pipe()
        curl.standardOutput = pipe
        curl.standardError = FileHandle.nullDevice
        try curl.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        curl.waitUntilExit()
        return data
    }
}
