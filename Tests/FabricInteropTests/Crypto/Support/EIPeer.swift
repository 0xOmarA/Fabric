import FabricJSON
import FabricTestHarness
import Foundation

/// One of the EI Python counterparts of `Tests/Peers/EI/` (EI 4.4) over JSON lines: the vodozemac oracle,
/// the secret-storage driver or the nio peer, started under the harness's run folder and stopped when the
/// body ends.
///
/// ```swift
/// let result = try await EIPeer.with(.ssssDriver) { driver in try await driver.send("key_check", arguments) }
/// ```
struct EIPeer: Sendable {
    /// The JSON-line connection.
    let peer: JSONLinePeer

    /// The scripts.
    enum Script: String {
        /// vodozemac 0.10 (level L2).
        case vodozemac = "vodo_oracle"
        /// The spec composed in Python (level L3).
        case ssssDriver = "ssss_driver"
        /// matrix-nio (level L1).
        case nio = "nio_e2ee"
    }

    /// Runs `body` with a started counterpart and stops it afterwards, also when `body` throws.
    static func with<Result: Sendable>(_ script: Script, _ body: (EIPeer) async throws -> Result) async throws -> Result {
        let environment = HarnessEnvironment.current
        let directory = try await HarnessPool.shared.allocateDirectory(suite: script.rawValue)
        let path = environment.peersDirectory.appending(path: "EI/\(script.rawValue).py", directoryHint: .notDirectory)
        let process = try ManagedProcess.launch(
            ProcessSpec(
                name: script.rawValue, executable: environment.python, arguments: [path.path(percentEncoded: false)],
                environment: ["PYTHONUNBUFFERED": "1", "PYTHONDONTWRITEBYTECODE": "1"],
                logFile: directory.appending(path: "\(script.rawValue).log", directoryHint: .notDirectory), input: .commands,
                output: .lines))
        let counterpart = EIPeer(peer: JSONLinePeer(process: process))
        do {
            let result = try await body(counterpart)
            await counterpart.peer.stop()
            return result
        } catch {
            await counterpart.peer.stop()
            throw error
        }
    }

    /// One command.
    func send(_ command: String, _ arguments: JSONValue, timeout: Duration = .seconds(60)) async throws -> JSONView {
        try await peer.send(command, arguments, timeout: timeout)
    }

    /// The same command for every item, in one round trip.
    func many(_ command: String, _ items: [JSONValue]) async throws -> [JSONView] {
        try await send("many", ["cmd": .string(command), "items": .array(items)], timeout: .seconds(300)).member("results").elements()
    }

    /// A folder for files exchanged with the counterpart, removed by the caller.
    static func scratchDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "fabric-ei-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
}

extension JSONView {
    /// Whether the counterpart accepted the input (`"accepted": true`).
    func accepted() throws -> Bool {
        try member("accepted").bool()
    }
}
