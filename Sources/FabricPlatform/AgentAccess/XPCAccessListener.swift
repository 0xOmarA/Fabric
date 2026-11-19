package import FabricAccount
internal import FabricCore
package import FabricMCP
package import FabricMCPRelay
package import Foundation
internal import os
internal import Synchronization

/// A measured client is what a connection's principal is in every Fabric process (agent access 3.5): the protocol
/// layer carries it opaquely, and the server reads it.
extension ClientMeasurement: PeerPrincipal {}

/// The agent's listener on its Mach service (agent access 3.4): `NSXPCListener(machServiceName:)` on
/// `<bundle id>.mcp`, which launchd reserves for Fabric's job. Each connection's code-signing requirement admits only
/// code signed as the helper, which on a Mac where Fabric's key is usable any same-user process can produce (0.5), so
/// nothing is granted on it: the peer's pid, read when the connection is accepted, starts the kernel measurement of
/// 3.5, and the measured parent's exit ends the connection. With no peer there is no thread and no wakeup: launchd
/// holds the port.
package final class XPCAccessListener: NSObject, MCPListener, NSXPCListenerDelegate, Sendable {
    /// The system listener, kept alive with this object (it holds its delegate weakly).
    private let listener = Mutex<NSXPCListener?>(nil)
    /// The service name.
    private let service: String
    /// The helper's code requirement.
    private let requirement: String
    /// Accepted connections.
    private let accepted: AsyncStream<any MCPConnection>
    /// Producer of `accepted`.
    private let acceptor: AsyncStream<any MCPConnection>.Continuation

    /// A listener on `service`, admitting peers that satisfy `requirement` (the helper's designated requirement,
    /// AA-P2); the hardened-runtime flag is checked by the measurement of the connecting code.
    package init(service: String, requirement: String) {
        self.service = service
        self.requirement = requirement
        (accepted, acceptor) = AsyncStream.makeStream(of: (any MCPConnection).self)
        super.init()
    }

    /// The service name of a bundle identifier.
    package static func serviceName(bundleIdentifier: String) -> String {
        bundleIdentifier + ".mcp"
    }

    /// The requirement on connecting code (3.4, AA-P2): signed as the helper `service` under Apple's anchor by the
    /// listener's own team, read from the listening process's own signature, so a helper copy signed by any other team
    /// never produces a connection; with no team (an ad-hoc test build) only the identifier can be required. A signature
    /// that could not be read gives a requirement no code meets (`SigningRequirement`), logged as a fault: before, it
    /// counted as an ad-hoc build, and any same-user ad-hoc program named like the helper passed for the life of the
    /// process.
    package static func helperRequirement(service: String, table: any ProcessTable = SystemProcessTable()) -> String {
        let own: OwnTeamReading
        do throws(ProcessTableFault) {
            own = try table.code(ProcessInfo.processInfo.processIdentifier).team.map { .team($0.rawValue) } ?? .noTeam
        } catch {
            Log.agentAccess.fault("the agent's own signature could not be read; no program connection is accepted: \(cases: error)")
            own = .unreadable
        }
        return SigningRequirement.text(identifier: service, ownTeam: own)
    }

    /// The measurement half of the agent's admission (3.5): a peer that could not be measured is closed as
    /// unidentifiable, so its bridge exits 69 with the fixed line; a measured one may be served, subject to the
    /// server's own checks (agent access on, the connection bounds of 12.2).
    package static func admitMeasuredOnly(_ measurement: PeerMeasurement) -> ConnectionAdmission {
        guard case .measured? = measurement.principal as? ClientMeasurement else {
            return .close(.unidentifiable)
        }
        return .serve
    }

    /// Checks in with launchd and starts accepting.
    package func start() {
        let service = service
        listener.withLock { listener in
            let system = NSXPCListener(machServiceName: service)
            system.delegate = self
            system.resume()
            listener = system
        }
    }

    /// Accepted connections, measured at their hello.
    package func connections() -> AsyncStream<any MCPConnection> {
        accepted
    }

    /// Accepts a connection: the requirement is set before it resumes; the connection object is retained by XPC
    /// while it is valid, and its handlers only finish the connection's stream.
    package func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        connection.setCodeSigningRequirement(requirement)
        let accepted = XPCAccessConnection(pid: connection.processIdentifier)
        connection.exportedInterface = AgentAccessInterfaces.agentEnd()
        connection.exportedObject = accepted
        connection.invalidationHandler = { accepted.peerWent() }
        connection.interruptionHandler = { accepted.peerWent() }
        connection.resume()
        acceptor.yield(accepted)
        return true
    }
}

/// One accepted connection: frames the bridge delivered, and frames queued for its outstanding `receive`. Its peer is
/// measured from a process table (the kernel's in the agent, a fake one in tests) and the measured parent is watched
/// with a real process source, so its exit ends the frames even when the peer stays.
package final class XPCAccessConnection: NSObject, MCPConnection, AgentAccessAgentEnd, Sendable {
    /// The peer's pid, read when the connection was accepted.
    private let pid: Int32
    /// Where processes and their code are read.
    private let table: any ProcessTable
    /// Where bundles are read.
    private let bundles: any BundleReader
    /// Bridge frames as they arrive; finishes when the peer goes or the measured client exits.
    package let frames: AsyncStream<BridgeFrame>
    /// Producer of `frames`.
    private let inbound: AsyncStream<BridgeFrame>.Continuation
    /// Frames for the bridge and its outstanding `receive`.
    private let outbound = Mutex(OutboundQueue())
    /// The parent watch, kept alive with the connection.
    private let watch = ParentWatch()

    /// A connection from `pid`, measured from `table` and `bundles`.
    package init(pid: Int32, table: any ProcessTable = SystemProcessTable(), bundles: any BundleReader = FileBundleReader()) {
        self.pid = pid
        self.table = table
        self.bundles = bundles
        (frames, inbound) = AsyncStream.makeStream(of: BridgeFrame.self)
        super.init()
    }

    /// The peer went away.
    func peerWent() {
        inbound.finish()
        outbound.withLock { $0.closed = true }
    }

    /// One frame from the bridge; anything that does not decode ends the connection.
    package func deliver(_ frame: Data) {
        guard let decoded = try? FrameCodec.decode(BridgeFrame.self, from: frame) else {
            inbound.finish()
            return
        }
        inbound.yield(decoded)
    }

    /// The bridge's outstanding receive: answered now with queued frames, or kept until a frame is sent.
    package func receive(reply: @escaping @Sendable (Data) -> Void) {
        let ready: Data? = outbound.withLock { queue in
            guard !queue.pending.isEmpty else {
                queue.waiting = reply
                return nil
            }
            defer {
                queue.pending = Data()
                queue.headBytes = 0
            }
            return queue.pending
        }
        if let ready {
            reply(ready)
        }
    }

    /// The bridge's first call.
    package func ping(reply: @escaping @Sendable () -> Void) {
        reply()
    }

    /// The kernel measurement of 3.5 from the connection's pid, cross-checked against the hello's parent; the
    /// measured parent's exit then closes the connection with `clientExited` and ends the frames.
    package func peer(for hello: BridgeHello) async -> PeerMeasurement {
        let table = table
        guard let record = try? table.process(pid), let code = try? table.code(pid) else {
            return PeerMeasurement(principal: ClientMeasurement.unidentifiable(.unreadable))
        }
        guard code.hardenedRuntime else {
            return PeerMeasurement(principal: ClientMeasurement.unidentifiable(.connectingCodeNotHardened))
        }
        let measurement = ClientMeasurer(table: table, bundles: bundles).measure(
            peer: ProcessID(pid: pid, started: record.started), declaredParent: hello.parent)
        if case .measured(let client) = measurement {
            watch.watch(client.process.pid) { [weak self] in
                self?.clientExited()
            }
        }
        return PeerMeasurement(principal: measurement)
    }

    /// Queues one frame for the bridge; a bridge that stopped receiving past the bound ends the connection.
    package func send(_ frame: AgentFrame) async throws(ConnectionClosed) {
        guard let bytes = try? FrameCodec.encode(frame) else {
            throw ConnectionClosed()
        }
        switch enqueue(bytes, part: QueuedPart.of(frame)) {
        case .now(let reply): reply(bytes)
        case .queued: break
        case .closed:
            inbound.finish()
            throw ConnectionClosed()
        }
    }

    /// The measured client exited (3.5): the bridge is told why, so it writes its fixed line and exits even if it
    /// would stay, and the frames end, which ends everything the connection started.
    private func clientExited() {
        let frame = AgentFrame.close(.clientExited)
        if let bytes = try? FrameCodec.encode(frame), case .now(let reply) = enqueue(bytes, part: QueuedPart.of(frame)) {
            reply(bytes)
        }
        inbound.finish()
    }

    /// Hands encoded frame bytes to the outstanding receive, or queues them within the bound (12.2): the frames of the
    /// first line in the queue, the one the bridge writes next, are not counted; every other frame may come to
    /// `MCPLimits.outboundQueueBytes`, and a frame past that ends the connection.
    private func enqueue(_ bytes: Data, part: QueuedPart) -> Delivery {
        outbound.withLock { queue in
            guard !queue.closed else {
                return .closed
            }
            if let waiting = queue.waiting {
                queue.waiting = nil
                return .now(waiting)
            }
            if queue.pending.isEmpty {
                queue.head = .awaitingLine
                queue.headBytes = 0
            }
            switch (queue.head, part) {
            case (.awaitingLine, .line), (.awaitingLine, .lineEnd), (.open, .lineEnd):
                queue.head = .closed
                queue.headBytes &+= bytes.count
            case (.awaitingLine, .lineChunk), (.open, .lineChunk):
                queue.head = .open
                queue.headBytes &+= bytes.count
            case (.awaitingLine, .other), (.open, .line), (.open, .other), (.closed, _):
                guard queue.pending.count &- queue.headBytes &+ bytes.count <= MCPLimits.outboundQueueBytes else {
                    queue.closed = true
                    return .closed
                }
            }
            queue.pending.append(bytes)
            return .queued
        }
    }

    /// Sends the close frame; the bridge exits on it, which ends the connection.
    package func close(_ reason: CloseReason) async {
        try? await send(.close(reason))
        inbound.finish()
    }
}

/// What a connection holds for its bridge.
private struct OutboundQueue {
    /// Length-prefixed frames not yet received.
    var pending = Data()
    /// The first line in `pending`, whose frames are not counted against the bound.
    var head = QueueHead.awaitingLine
    /// The bytes of the head line's frames in `pending`.
    var headBytes = 0
    /// The bridge's outstanding receive.
    var waiting: (@Sendable (Data) -> Void)?
    /// Whether the connection ended.
    var closed = false
}

/// The first line in a connection's queue (agent access 12.2): the line being written, whose frames are not counted.
private enum QueueHead {
    /// No line's frame is queued yet.
    case awaitingLine
    /// A chunked line whose end is not queued yet: its later chunks join it.
    case open
    /// The first line is whole: every later frame is counted.
    case closed
}

/// What a queued frame is to the bound (agent access 12.2).
private enum QueuedPart: Equatable {
    /// A whole line.
    case line
    /// Part of a chunked line.
    case lineChunk
    /// The end of a chunked line.
    case lineEnd
    /// Any other frame.
    case other

    /// The part `frame` is.
    static func of(_ frame: AgentFrame) -> QueuedPart {
        switch frame {
        case .line: .line
        case .lineChunk: .lineChunk
        case .lineEnd: .lineEnd
        case .received, .retain, .release, .onDrop, .onGiveUp, .settled, .statFile, .readFile, .close: .other
        }
    }
}

/// Where a sent frame goes.
private enum Delivery {
    /// To the outstanding receive now.
    case now(@Sendable (Data) -> Void)
    /// Into the queue.
    case queued
    /// Nowhere: the connection ended.
    case closed
}

/// A `DispatchSource` process source on the measured parent (agent access 3.5 step 4): a kernel event registration
/// with no thread and no wakeup until the exit, whose handler only finishes the connection's stream.
final class ParentWatch: Sendable {
    /// The source, once watching.
    private let source = Mutex<(any DispatchSourceProcess)?>(nil)

    /// An idle watch.
    init() {}

    /// Calls `exited` once when `pid` exits.
    func watch(_ pid: Int32, exited: @escaping @Sendable () -> Void) {
        source.withLock { source in
            let process = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: .global())
            process.setEventHandler(handler: exited)
            process.resume()
            source = process
        }
    }

    /// Stops watching.
    deinit {
        source.withLock { $0?.cancel() }
    }
}
