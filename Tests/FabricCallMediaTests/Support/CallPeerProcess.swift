import FabricJSON
import FabricTestScratch
import Foundation
import Synchronization

/// The aiortc call peer (`Tests/Peers/calls/call_peer.py`) as a JSON-lines child process (ES 1.13.2).
///
/// Commands go to its standard input with an id; answers and events come back on standard output and are kept
/// from launch, so nothing the peer said before a test looked is lost. The peer exits at the end of its standard
/// input, which is also the lifeline: when the test process dies, the pipe closes and so does the peer. Python
/// runs unbuffered, without bytecode caches (the script lives in the repository), and with `TMPDIR` in the
/// test's scratch folder.
final class CallPeerProcess: Sendable {
    /// The Python of the repository's tool folder (or `FABRIC_PYTHON`).
    static var python: URL {
        if let override = ProcessInfo.processInfo.environment["FABRIC_PYTHON"] {
            return URL(filePath: override)
        }
        return repositoryRoot.appending(path: ".tools/venv/bin/python")
    }

    /// The repository this test file belongs to.
    static let repositoryRoot = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent()

    /// The peer's operating-system process identifier.
    let processIdentifier: Int32
    /// The user the peer signals as.
    let user: String
    /// The write end of the peer's standard input.
    private let input: FileHandle
    /// Output lines and the exit.
    private let state: PeerOutputBox

    /// Starts the peer with the pipe transport, signalling as `user`, logging into `folder`.
    static func launch(user: String, folder: URL) throws -> CallPeerProcess {
        let process = Process()
        process.executableURL = python
        process.arguments = [
            repositoryRoot.appending(path: "Tests/Peers/calls/call_peer.py").path(), "--transport", "pipe", "--user", user,
        ]
        process.environment = ProcessInfo.processInfo.environment.merging(
            ["PYTHONUNBUFFERED": "1", "PYTHONDONTWRITEBYTECODE": "1", "TMPDIR": folder.path()]) { _, new in new }
        let log = folder.appending(path: "call-peer.log")
        _ = FileManager.default.createFile(atPath: log.path(), contents: nil)
        process.standardError = try FileHandle(forWritingTo: log)
        let inputPipe = Pipe()
        let outputPipe = Pipe()
        process.standardInput = inputPipe
        process.standardOutput = outputPipe
        let state = PeerOutputBox()
        process.terminationHandler = { finished in
            let status = finished.terminationStatus
            state.withLock { $0.exit = .exited(status) }
        }
        let reader = outputPipe.fileHandleForReading
        reader.readabilityHandler = { handle in
            let data = handle.availableData
            guard !data.isEmpty else {
                handle.readabilityHandler = nil
                return
            }
            state.withLock { $0.append(data) }
        }
        try process.run()
        try? inputPipe.fileHandleForReading.close()
        try? outputPipe.fileHandleForWriting.close()
        return CallPeerProcess(
            processIdentifier: process.processIdentifier, user: user, input: inputPipe.fileHandleForWriting, state: state)
    }

    /// A handle over a launched peer.
    private init(processIdentifier: Int32, user: String, input: FileHandle, state: PeerOutputBox) {
        self.processIdentifier = processIdentifier
        self.user = user
        self.input = input
        self.state = state
    }

    /// Sends `command` and returns its `result`, failing on `ok: false`, on exit and after `timeout`.
    func send(_ command: String, _ arguments: JSONValue = [:], timeout: Duration = .seconds(30)) async throws -> JSONView {
        let identifier = state.withLock { state in
            defer { state.nextIdentifier += 1 }
            return state.nextIdentifier
        }
        let message: JSONValue = ["id": .number(JSONNumber(identifier)), "cmd": .string(command), "args": arguments]
        try input.write(contentsOf: Data(message.encoded() + [0x0A]))
        let answer = try await eventually("the call peer to answer \(command)", timeout: timeout) { () throws -> JSONView? in
            if let answer = state.withLock({ $0.answers[identifier] }) {
                return answer
            }
            if case .exited(let status) = state.withLock({ $0.exit }) {
                throw RigFailure.peerExited(status)
            }
            return nil
        }
        guard try answer.member("ok").bool() else {
            throw RigFailure.peerRefused(command, String(decoding: try answer.member("error").raw.bytes, as: UTF8.self))
        }
        return try answer.member("result")
    }

    /// The events named `name` received so far, from position `start` of that kind on.
    func events(named name: String, from start: Int = 0) -> [JSONView] {
        let all = state.withLock { state in state.events.filter { $0.name == name }.map(\.data) }
        return start < all.count ? Array(all[start...]) : []
    }

    /// Closes the peer's standard input and waits for it to exit, killing it after 5 s.
    func stop() async {
        try? input.close()
        let exited = try? await eventually("the call peer to exit", timeout: .seconds(5)) { () -> Bool? in
            switch state.withLock({ $0.exit }) {
            case .running: nil
            case .exited: true
            }
        }
        if exited == nil {
            kill(processIdentifier, SIGKILL)
            _ = try? await eventually("the call peer to die", timeout: .seconds(5)) { () -> Bool? in
                switch state.withLock({ $0.exit }) {
                case .running: nil
                case .exited: true
                }
            }
        }
    }
}

/// The peer's output, shared by the reading and termination handlers and the handle.
private final class PeerOutputBox: Sendable {
    /// The output.
    private let output = Mutex(PeerOutput())

    /// An empty output.
    init() {}

    /// Runs `body` with the output locked.
    func withLock<R>(_ body: (inout PeerOutput) -> R) -> R {
        output.withLock { body(&$0) }
    }
}

/// What the peer wrote so far, and whether it exited.
private struct PeerOutput: Sendable {
    /// The next command id.
    var nextIdentifier = 1
    /// Bytes of an unfinished line.
    var partial: [UInt8] = []
    /// Answers by command id.
    var answers: [Int: JSONView] = [:]
    /// Events in arrival order.
    var events: [PeerEvent] = []
    /// Whether the process exited.
    var exit = PeerExit.running

    /// Appends output bytes, parsing every finished line.
    mutating func append(_ data: Data) {
        partial += data
        while let newline = partial.firstIndex(of: 0x0A) {
            let line = Array(partial[..<newline])
            partial.removeSubrange(...newline)
            guard let document = try? JSONDocument.parse(line) else {
                continue
            }
            let root = document.root
            if let name = try? root[JSONKey("event")]?.string(), let data = root[JSONKey("data")] {
                events.append(PeerEvent(name: name, data: data))
            } else if let identifier = try? root[JSONKey("id")]?.int64() {
                answers[Int(identifier)] = root
            }
        }
    }
}

/// One event line.
private struct PeerEvent: Sendable {
    /// The event name.
    let name: String
    /// Its data.
    let data: JSONView
}

/// Whether the peer process runs.
private enum PeerExit: Sendable {
    /// Still running.
    case running
    /// Exited with this status.
    case exited(Int32)
}
