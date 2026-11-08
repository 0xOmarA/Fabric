import FabricAccount
import FabricCore
@testable import FabricHostKit
import FabricJSON
import FabricMCP
import FabricMCPRelay
import FabricPlatform
import FabricRuntime
import Foundation
import Synchronization

/// A listener the test feeds connections into, in place of the host's loopback port (agent access 3.10, 17.3): the
/// service it is handed to is the one `AgentAccess.compose` builds from the host's own parts, and every wait the server
/// makes on it (the next connection, the next frame) is a tracked wait, so the host's manual clocks settle while the
/// server waits for the test.
final class TrackedAccessListener: MCPListener {
    /// The connections the test opened.
    private let opened = TrackedStream<any MCPConnection>.makeStream()

    /// A listener with no connection yet.
    init() {}

    /// The connections, read through a tracked wait.
    func connections() -> AsyncStream<any MCPConnection> {
        let reader = TrackedReader(opened.stream)
        return AsyncStream(unfolding: { await reader.next() })
    }

    /// Opens a connection of the client named `name`, measured as the host's listener measures a relay's preamble.
    func open(clientNamed name: String) -> InProcessClient {
        let connection = TrackedAccessConnection(clientName: name)
        opened.continuation.yield(connection)
        return InProcessClient(connection: connection)
    }
}

/// One connection the test drives frame by frame over tracked streams.
final class TrackedAccessConnection: MCPConnection {
    /// The client's name, measured as the test identity `.signed(team: "TESTTEAM01", identifier: name)`.
    private let clientName: String
    /// The frames the test sends.
    private let inbound = TrackedStream<BridgeFrame>.makeStream()
    /// The frames the server sent.
    let outbound = TrackedStream<AgentFrame>.makeStream()
    /// Why the server closed the connection, once it did.
    private let closedWith = Mutex<CloseReason?>(nil)

    /// A connection of `clientName`.
    init(clientName: String) {
        self.clientName = clientName
    }

    /// The frames the test sent, read through a tracked wait.
    var frames: AsyncStream<BridgeFrame> {
        let reader = TrackedReader(inbound.stream)
        return AsyncStream(unfolding: { await reader.next() })
    }

    /// The test identity, measured as `HostAccessListener` measures it, with this test process as the client process.
    func peer(for hello: BridgeHello) async -> PeerMeasurement {
        let code = ClientCode.signed(team: HostAccessListener.testTeam, identifier: SigningIdentifier(clientName))
        guard let process = try? SystemProcessTable().process(ProcessInfo.processInfo.processIdentifier) else {
            return PeerMeasurement(principal: ClientMeasurement.unidentifiable(.unreadable))
        }
        let client = MeasuredClient(
            code: code, kind: ClientHostKinds.classify(code, bundle: nil).kind, displayName: .signingIdentifier(clientName),
            executable: ExecutablePath("/test/\(clientName)"), bundlePath: nil, process: ProcessID(pid: process.pid, started: process.started),
            warnings: [], steps: 0, steppedOverShell: false)
        return PeerMeasurement(principal: ClientMeasurement.measured(client))
    }

    /// Hands the frame to the test.
    func send(_ frame: AgentFrame) async throws(ConnectionClosed) {
        outbound.continuation.yield(frame)
    }

    /// Records the reason and ends both directions.
    func close(_ reason: CloseReason) async {
        closedWith.withLock { $0 = reason }
        inbound.continuation.finish()
        outbound.continuation.finish()
    }

    /// The test sends a frame.
    func push(_ frame: BridgeFrame) {
        inbound.continuation.yield(frame)
    }

    /// The test's side goes away, as a bridge that exits.
    func drop() {
        inbound.continuation.finish()
    }

    /// Why the server closed the connection, `nil` while it has not.
    var closeReason: CloseReason? {
        closedWith.withLock { $0 }
    }
}

/// The test's side of one connection: a bridge that sends JSON-RPC lines and reads the server's.
final class InProcessClient: Sendable {
    /// The connection.
    let connection: TrackedAccessConnection
    /// The server's frames.
    private let reader: TrackedReader<AgentFrame>
    /// The next line number.
    private let nextSeq = Mutex<UInt64>(1)

    /// The client of `connection`, whose hello is sent at once.
    init(connection: TrackedAccessConnection) {
        self.connection = connection
        reader = TrackedReader(connection.outbound.stream)
        connection.push(.hello(BridgeHello(mode: .standard, parent: ProcessInfo.processInfo.processIdentifier, relay: .random(), resumed: false)))
    }

    /// Sends one line.
    func send(_ text: String) {
        let seq = LineSequence(nextSeq.withLock { seq in
            defer { seq += 1 }
            return seq
        })
        connection.push(.lineChunk(seq: seq, bytes: Data(text.utf8)))
        connection.push(.lineEnd(seq: seq))
    }

    /// Sends `line` and answers the server's response to request `id` (notifications and other lines are skipped);
    /// `.null` when the connection ended first.
    func request(_ id: Int, _ line: String) async -> JSONValue {
        send(line)
        while let answer = await nextLine() {
            if answer[member: "id"] == .number(JSONNumber(id)) {
                return answer
            }
        }
        return .null
    }

    /// The next whole line the server wrote, `nil` once the connection ended.
    func nextLine() async -> JSONValue? {
        var partial: [UInt8] = []
        while let frame = await reader.next() {
            switch frame {
            case .line(let bytes, _):
                return Self.parsed(Array(bytes))
            case .lineChunk(let bytes):
                partial += bytes
            case .lineEnd:
                return Self.parsed(partial)
            case .received, .retain, .release, .onDrop, .onGiveUp, .settled, .statFile, .readFile, .close:
                continue
            }
        }
        return nil
    }

    /// The line `bytes` as a value, `.null` when it is not JSON.
    private static func parsed(_ bytes: [UInt8]) -> JSONValue {
        (try? JSONDocument.parse(bytes).root.value()) ?? .null
    }

    /// A 2025-06-18 `initialize` and `notifications/initialized`, answered with the initialize result.
    func initialize() async -> JSONValue {
        let answer = await request(
            1, #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"test","version":"1"}}}"#)
        send(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#)
        return answer
    }

    /// `tools/call` of `name` with the JSON object `arguments` as request `id`, answered with its response.
    func call(_ id: Int, _ name: String, _ arguments: String) async -> JSONValue {
        await request(id, #"{"jsonrpc":"2.0","id":\#(id),"method":"tools/call","params":{"name":"\#(name)","arguments":\#(arguments)}}"#)
    }
}

/// Reads a tracked stream from whichever task calls `next()`: the server's tracked tasks park on it, and the untracked
/// test task waits on it for the server's lines.
actor TrackedReader<Element: Sendable> {
    /// The stream's iterator.
    private var iterator: TrackedStream<Element>.Iterator

    /// A reader of `stream`.
    init(_ stream: TrackedStream<Element>) {
        iterator = stream.makeAsyncIterator()
    }

    /// The next element, `nil` once the stream ended.
    func next() async -> Element? {
        var current = iterator
        let element = await current.next()
        iterator = current
        return element
    }
}
