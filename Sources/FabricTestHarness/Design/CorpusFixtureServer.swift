internal import FabricJSON
internal import Foundation

/// The corpus's link preview fixture (ES 1.13.5 FixtureHTTP, DESIGN.md 5.2 row 6): a folder served on 127.0.0.1 by
/// `Tests/Peers/media/fixture_http.py`, so tuwunel (`previews: .localFixtures`) builds the OpenGraph preview of a
/// page the corpus wrote. It exits when its standard input closes, the harness's lifeline.
package struct CorpusFixtureServer: Sendable {
    /// The server process.
    package let process: ManagedProcess
    /// Its port.
    package let port: Int

    /// Serves `folder` until `stop()`.
    static func serve(_ folder: URL) async throws(CorpusFailure) -> CorpusFixtureServer {
        let environment = HarnessEnvironment.current
        do {
            let process = try ManagedProcess.launch(
                ProcessSpec(
                    name: "fixture-http", executable: environment.python,
                    arguments: [
                        environment.peersDirectory.appending(path: "media/fixture_http.py").path(percentEncoded: false), folder.path(percentEncoded: false),
                    ],
                    environment: ["PYTHONUNBUFFERED": "1", "PYTHONDONTWRITEBYTECODE": "1", "TMPDIR": folder.path(percentEncoded: false)],
                    logFile: folder.appending(path: "fixture-http.log"), input: .commands, output: .lines))
            let port = try await eventuallyFinds("fixture-http to print its port") { () async throws -> Int? in
                try process.output.lines.first.map { try JSONDocument.parse(Array($0.utf8)).root.decode(Int.self, at: "port") }
            }
            return CorpusFixtureServer(process: process, port: port)
        } catch {
            throw .harness(error)
        }
    }

    /// The URL of `name` on the server.
    package func url(_ name: String) -> String {
        "http://127.0.0.1:\(port)/\(name)"
    }

    /// Stops the server.
    package func stop() async {
        process.closeInput()
        if await process.waitForExit(timeout: .seconds(3)) == nil {
            process.send(.kill)
            _ = await process.waitForExit(timeout: .seconds(5))
        }
    }
}
