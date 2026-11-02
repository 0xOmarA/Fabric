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

    /// Serves `folder` until `stop()`, once the server printed its port: the first line of its output, awaited as an
    /// event (it ends early only when the process exits).
    static func serve(_ folder: URL) async throws(CorpusFailure) -> CorpusFixtureServer {
        let environment = HarnessEnvironment.current
        let process: ManagedProcess
        do {
            process = try ManagedProcess.launch(
                ProcessSpec(
                    name: "fixture-http", executable: environment.python,
                    arguments: [
                        environment.peersDirectory.appending(path: "media/fixture_http.py").path(percentEncoded: false), folder.path(percentEncoded: false),
                    ],
                    environment: ["PYTHONUNBUFFERED": "1", "PYTHONDONTWRITEBYTECODE": "1", "TMPDIR": folder.path(percentEncoded: false)],
                    logFile: folder.appending(path: "fixture-http.log"), input: .commands, output: .lines))
        } catch {
            throw .harness(error)
        }
        switch await process.output.firstLine(where: { _ in true }) {
        case .found(let line):
            do {
                return CorpusFixtureServer(process: process, port: try JSONDocument.parse(Array(line.utf8)).root.decode(Int.self, at: "port"))
            } catch {
                process.closeInput()
                _ = await process.exited()
                throw .harness(.notReady(name: process.name, reason: "no port in \(line): \(error)", logTail: process.logTail(lines: 40)))
            }
        case .ended:
            let exit = await process.exited()
            throw .harness(.processExited(name: process.name, exit: exit, logTail: process.logTail(lines: 40)))
        case .cancelled:
            process.closeInput()
            _ = await process.exited()
            throw .harness(.cancelled(what: "fixture-http to print its port"))
        }
    }

    /// The URL of `name` on the server.
    package func url(_ name: String) -> String {
        "http://127.0.0.1:\(port)/\(name)"
    }

    /// Stops the server.
    package func stop() async {
        process.closeInput()
        _ = await process.exited()
    }
}
