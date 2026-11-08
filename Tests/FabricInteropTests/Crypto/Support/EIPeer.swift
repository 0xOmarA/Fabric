import FabricJSON
import FabricTestHarness
import Foundation

/// One of the EI Python counterparts of `Tests/Peers/EI/` (EI 4.4) over JSON lines: the vodozemac oracle,
/// the secret-storage driver or the nio peer.
///
/// Each script runs as one process for the whole test process (`SharedOracles`): the first test that asks for it
/// launches it, every later suite talks to the same process, and it ends when the test process does (its standard
/// input is its lifeline). The counterparts keep no state between commands but the objects a command made, which
/// later commands name by handle, so suites sharing one process cannot see each other's work; what a launch costs
/// (a Python start and the import of nio or vodozemac) is paid once per script instead of once per test.
///
/// ```swift
/// let result = try await EIPeer.with(.ssssDriver) { driver in try await driver.send("key_check", arguments) }
/// ```
struct EIPeer: Sendable {
    /// The JSON-line connection.
    let peer: JSONLinePeer

    /// The scripts.
    enum Script: String, Sendable {
        /// vodozemac 0.10 (level L2).
        case vodozemac = "vodo_oracle"
        /// The spec composed in Python (level L3).
        case ssssDriver = "ssss_driver"
        /// matrix-nio (level L1).
        case nio = "nio_e2ee"
    }

    /// Runs `body` with the test process's running counterpart of `script`, launched now when none runs.
    static func with<Result: Sendable>(_ script: Script, _ body: (EIPeer) async throws -> Result) async throws -> Result {
        try await body(EIPeer(peer: try await SharedOracles.instance.peer(running: script)))
    }

    /// One command.
    func send(_ command: String, _ arguments: JSONValue) async throws -> JSONView {
        try await peer.send(command, arguments)
    }

    /// The same command for every item, in one round trip.
    func many(_ command: String, _ items: [JSONValue]) async throws -> [JSONView] {
        try await send("many", ["cmd": .string(command), "items": .array(items)]).member("results").elements()
    }
}

extension JSONView {
    /// Whether the counterpart accepted the input (`"accepted": true`).
    func accepted() throws -> Bool {
        try member("accepted").bool()
    }
}

/// The test process's one running process per EI script, launched by the first caller that needs it and again when
/// the last one died; none is stopped, since each ends with the test process.
actor SharedOracles {
    /// The test process's launcher.
    static let instance = SharedOracles()

    /// The connection to each script's current process, running or ended.
    private var current: [EIPeer.Script: JSONLinePeer] = [:]
    /// How many processes of each script this launcher started.
    private var launched: [EIPeer.Script: Int] = [:]

    /// The running process of `script`, launched now when there is none or the last one ended.
    func peer(running script: EIPeer.Script) async throws -> JSONLinePeer {
        if let peer = current[script], peer.process.exit == nil {
            return peer
        }
        let environment = HarnessEnvironment.current
        let directory = try await HarnessPool.shared.allocateDirectory(suite: script.rawValue)
        // Another caller may have launched the script while this one waited for its folder.
        if let peer = current[script], peer.process.exit == nil {
            return peer
        }
        let path = environment.peersDirectory.appending(path: "EI/\(script.rawValue).py", directoryHint: .notDirectory)
        let process = try ManagedProcess.launch(
            ProcessSpec(
                name: script.rawValue, executable: environment.python, arguments: [path.path(percentEncoded: false)],
                environment: ["PYTHONUNBUFFERED": "1", "PYTHONDONTWRITEBYTECODE": "1"],
                logFile: directory.appending(path: "\(script.rawValue).log", directoryHint: .notDirectory), input: .commands,
                output: .lines))
        let peer = JSONLinePeer(process: process)
        current[script] = peer
        launched[script, default: 0] += 1
        return peer
    }

    /// How many processes of `script` this test process launched: one once it runs, however many suites used it.
    func launches(of script: EIPeer.Script) -> Int {
        launched[script, default: 0]
    }
}
