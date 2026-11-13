internal import FabricAccount
internal import FabricCore
package import FabricMCP
internal import FabricMCPRelay
internal import FabricPlatform
internal import Foundation
internal import Network
internal import os
internal import Synchronization

/// The test host's listener (agent access 3.10): loopback TCP on a reserved port in place of the Mach service, since
/// unattended suites register no launchd job. Each connection starts with the relay's `HostRelayPreamble`, from which
/// the listener produces the same `PeerMeasurement` type the production listener does: the test identity
/// `.signed(team: "TESTTEAM01", identifier: <name>)`, with the relay's real parent as the measured process. From there
/// every check is production code, so one Python interpreter can play several clients.
///
/// `start()` binds the port and accepts at once (the test host). `bind()` binds it and holds every connection until
/// `accept()`, as launchd holds the Mach service's port until the agent's composition starts its listener
/// (`AgentAccessEndpoint.start`), so a test that composes the agent as it ships serves a client only once the composition
/// has started agent access, never before and never without it.
package struct HostAccessListener: MCPListener {
    /// The listener, created at init so its readiness can be awaited before clients start.
    private let listener: NWListener
    /// Accepted connections. A tracked stream, so the server's accept loop parked with no client connecting is idle to
    /// the host's settle (backbone 3.7) and a rig can settle while an agent-access host listens.
    private let accepted: TrackedStream<NWConnection>
    /// Producer of `accepted`.
    private let acceptor: TrackedStream<NWConnection>.Continuation
    /// Listener state changes.
    private let states: AsyncStream<NWListener.State>
    /// Producer of `states`.
    private let stateQueue: AsyncStream<NWListener.State>.Continuation
    /// Whether connections are accepted yet, and the ones held until they are.
    private let gate = AcceptGate()

    /// The team every test identity carries.
    static let testTeam = TeamIdentifier("TESTTEAM01")

    /// A listener on `127.0.0.1:port`, or on a free loopback port the system picks; it accepts nothing until `start()`.
    package init(port: HostAccessPort) throws(HostAccessFault) {
        let endpointPort: NWEndpoint.Port
        switch port {
        case .fixed(let number):
            guard let given = NWEndpoint.Port(rawValue: number) else {
                throw .badPort
            }
            endpointPort = given
        case .anyFree:
            endpointPort = .any
        }
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: endpointPort)
        parameters.allowLocalEndpointReuse = true
        do {
            listener = try NWListener(using: parameters)
        } catch {
            throw .cannotListen
        }
        let connections = TrackedStream.makeStream(of: NWConnection.self)
        accepted = connections.stream
        acceptor = connections.continuation
        (states, stateQueue) = AsyncStream.makeStream(of: NWListener.State.self)
    }

    /// Starts listening and accepting, waits until the port is bound and answers it (the system's pick for `.anyFree`).
    package func start() async throws(HostAccessFault) -> UInt16 {
        let port = try await bind()
        accept()
        return port
    }

    /// Binds the port and waits until it is bound, answering it, holding every connection until `accept()`.
    package func bind() async throws(HostAccessFault) -> UInt16 {
        let acceptor = acceptor
        let stateQueue = stateQueue
        let gate = gate
        listener.newConnectionHandler = { connection in
            gate.arrived(connection, to: acceptor)
        }
        listener.stateUpdateHandler = { state in
            stateQueue.yield(state)
        }
        listener.start(queue: DispatchQueue(label: "fabric-host.access-listener"))
        for await state in states {
            switch state {
            case .ready:
                guard let bound = listener.port?.rawValue else {
                    throw .cannotListen
                }
                return bound
            case .failed, .cancelled:
                throw .cannotListen
            case .setup, .waiting:
                continue
            @unknown default:
                continue
            }
        }
        throw .cannotListen
    }

    /// Accepts connections from now on, the held ones first in their order; a second call does nothing. Whether this
    /// call opened the gate.
    @discardableResult
    package func accept() -> Bool {
        gate.open(to: acceptor)
    }

    /// Whether `accept()` was called.
    package var accepting: Bool {
        gate.isOpen
    }

    /// Stops listening and frees the port.
    package func stop() {
        listener.cancel()
    }

    /// Accepted connections as protocol connections.
    package func connections() -> AsyncStream<any MCPConnection> {
        let accepted = accepted
        let iterator = AcceptedConnections(accepted.makeAsyncIterator())
        return AsyncStream(unfolding: { await iterator.next() })
    }
}

/// Holds the connections that arrive before the listener accepts, then hands them on in order (`HostAccessListener`).
private final class AcceptGate: Sendable {
    /// Whether the gate is open, and the connections held while it was not.
    private let state = Mutex<(open: Bool, held: [NWConnection])>((false, []))

    /// Whether the gate was opened.
    var isOpen: Bool {
        state.withLock { $0.open }
    }

    /// A connection arrived: handed on while the gate is open, held otherwise.
    func arrived(_ connection: NWConnection, to acceptor: TrackedStream<NWConnection>.Continuation) {
        state.withLock { state in
            if state.open {
                acceptor.yield(connection)
            } else {
                state.held.append(connection)
            }
        }
    }

    /// Opens the gate, handing on the held connections in order; whether this call opened it.
    func open(to acceptor: TrackedStream<NWConnection>.Continuation) -> Bool {
        state.withLock { state in
            guard !state.open else {
                return false
            }
            state.open = true
            for connection in state.held {
                acceptor.yield(connection)
            }
            state.held = []
            return true
        }
    }
}

/// Why the host's listener could not start.
package enum HostAccessFault: Error, Sendable, Equatable {
    /// The port is not a TCP port.
    case badPort
    /// The port could not be bound.
    case cannotListen
}

/// Turns accepted `NWConnection`s into started `HostConnection`s.
private actor AcceptedConnections {
    /// The accepted connections.
    private var iterator: TrackedStream<NWConnection>.Iterator

    /// Wraps the accepted stream.
    init(_ iterator: TrackedStream<NWConnection>.Iterator) {
        self.iterator = iterator
    }

    /// The next connection that started; ones that fail to start are skipped.
    func next() async -> (any MCPConnection)? {
        while true {
            var current = iterator
            let next = await current.next()
            iterator = current
            guard let connection = next else {
                return nil
            }
            let link = LoopbackLink(connection: connection)
            if await link.start() {
                return HostConnection(link: link)
            }
        }
        return nil
    }
}

/// One accepted loopback connection: the preamble, then bridge frames.
private struct HostConnection: MCPConnection {
    /// The link.
    let link: LoopbackLink
    /// Reads the preamble, then frames.
    private let reader: PreambleReader

    /// A connection over a started link.
    init(link: LoopbackLink) {
        self.link = link
        reader = PreambleReader(link: link)
    }

    /// The relay's frames after the preamble.
    var frames: AsyncStream<BridgeFrame> {
        let reader = reader
        return AsyncStream(unfolding: { await reader.nextFrame() })
    }

    /// The test identity from the preamble; the relay's real parent is the measured process, so the parent watch and
    /// the exit of the client behave as in production.
    func peer(for hello: BridgeHello) async -> PeerMeasurement {
        guard let preamble = await reader.preamble() else {
            return PeerMeasurement(principal: ClientMeasurement.unidentifiable(.unreadable))
        }
        guard let parent = try? SystemProcessTable().process(hello.parent) else {
            return PeerMeasurement(principal: ClientMeasurement.unidentifiable(.unreadable))
        }
        let code = Self.code(of: preamble.clientName)
        let classification = ClientHostKinds.classify(code, bundle: nil)
        let unsigned = if case .unstable = code { true } else { false }
        let client = MeasuredClient(
            code: code, kind: classification.kind, displayName: unsigned ? .fabricTitle : .signingIdentifier(preamble.clientName),
            executable: ExecutablePath(unsigned ? String(preamble.clientName.dropFirst(Self.unsignedPrefix.count)) : "/test/\(preamble.clientName)"),
            bundlePath: nil,
            process: ProcessID(pid: parent.pid, started: parent.started), warnings: [], steps: 0, steppedOverShell: false)
        return PeerMeasurement(principal: ClientMeasurement.measured(client))
    }

    /// The prefix of a test identity that stands for unsigned code at the path after it (`unsigned:/Users/me/bin/tool`),
    /// measured as the production measurer measures an unsigned program: its code directory hash and its path.
    static let unsignedPrefix = "unsigned:"

    /// The code a test identity measures as: unsigned code at a path for `unsigned:<path>`, signed test code otherwise.
    static func code(of name: String) -> ClientCode {
        guard name.hasPrefix(unsignedPrefix) else {
            return .signed(team: HostAccessListener.testTeam, identifier: SigningIdentifier(name))
        }
        let path = String(name.dropFirst(unsignedPrefix.count))
        // A stand-in code directory hash, one per path: 20 bytes of FNV-1a over the path, salted by each byte's index.
        let bytes = (0..<20).map { index -> UInt8 in
            var hash: UInt64 = 0xcbf2_9ce4_8422_2325 ^ UInt64(index)
            for byte in path.utf8 {
                hash = (hash ^ UInt64(byte)) &* 0x0000_0100_0000_01b3
            }
            return UInt8(truncatingIfNeeded: hash >> 24)
        }
        return .unstable(cdhash: CodeDirectoryHash(bytes: bytes), path: ExecutablePath(path))
    }

    /// Sends one frame.
    func send(_ frame: AgentFrame) async throws(ConnectionClosed) {
        guard let bytes = try? FrameCodec.encode(frame) else {
            throw ConnectionClosed()
        }
        link.write(bytes)
    }

    /// Sends the close frame and ends the connection once the network stack took every frame written before it, so
    /// the relay reads the close frame and writes its fixed line (3.7) rather than seeing the connection drop under a
    /// frame the cancel discarded.
    func close(_ reason: CloseReason) async {
        if let bytes = try? FrameCodec.encode(AgentFrame.close(reason)) {
            link.write(bytes)
        }
        await link.drained()
        link.close()
    }
}

/// Reads one connection's preamble, then its bridge frames.
private actor PreambleReader {
    /// The link's bytes.
    private var bytes: TrackedStream<Data>.Iterator
    /// The body cutter.
    private var bodies = FrameBodies()
    /// Bodies cut and not yet decoded.
    private var pending: [Data] = []
    /// The preamble, once read.
    private var read: PreambleState = .unread

    /// Whether the preamble was read.
    private enum PreambleState {
        /// Not yet.
        case unread
        /// Read.
        case read(HostRelayPreamble)
        /// The first frame was not a preamble.
        case malformed
    }

    /// A reader over a link.
    init(link: LoopbackLink) {
        bytes = link.received.makeAsyncIterator()
    }

    /// The preamble, reading it first if needed.
    func preamble() async -> HostRelayPreamble? {
        if case .unread = read {
            guard let body = await nextBody() else {
                read = .malformed
                return nil
            }
            if let preamble = try? FrameCodec.decode(HostRelayPreamble.self, from: body) {
                read = .read(preamble)
            } else {
                read = .malformed
            }
        }
        if case .read(let preamble) = read {
            return preamble
        }
        return nil
    }

    /// The next bridge frame after the preamble.
    func nextFrame() async -> BridgeFrame? {
        guard await preamble() != nil, let body = await nextBody() else {
            return nil
        }
        return try? FrameCodec.decode(BridgeFrame.self, from: body)
    }

    /// The next frame body.
    private func nextBody() async -> Data? {
        while pending.isEmpty {
            var current = bytes
            let next = await current.next()
            bytes = current
            guard let chunk = next, let cut = try? bodies.consume(chunk) else {
                return nil
            }
            pending = cut
        }
        return pending.removeFirst()
    }
}
