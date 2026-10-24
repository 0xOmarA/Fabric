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

/// One accepted connection: frames the bridge delivered, and frames queued for its outstanding `receive`.
final class XPCAccessConnection: NSObject, MCPConnection, AgentAccessAgentEnd, Sendable {
    /// The peer's pid, read when the connection was accepted.
    private let pid: Int32
    /// Bridge frames as they arrive; finishes when the peer goes or the measured client exits.
    let frames: AsyncStream<BridgeFrame>
    /// Producer of `frames`.
    private let inbound: AsyncStream<BridgeFrame>.Continuation
    /// Frames for the bridge and its outstanding `receive`.
    private let outbound = Mutex(OutboundQueue())
    /// The parent watch, kept alive with the connection.
    private let watch = ParentWatch()
    /// The most bytes queued for a bridge that stopped receiving before the connection is ended (12.2: 2 MiB behind a
    /// line of at most the 6 MiB outbound bound).
    static let queueBound = 8 * 1024 * 1024

    /// A connection from `pid`.
    init(pid: Int32) {
        self.pid = pid
        (frames, inbound) = AsyncStream.makeStream(of: BridgeFrame.self)
        super.init()
    }

    /// The peer went away.
    func peerWent() {
        inbound.finish()
        outbound.withLock { $0.closed = true }
    }

    /// One frame from the bridge; anything that does not decode ends the connection.
    func deliver(_ frame: Data) {
        guard let decoded = try? FrameCodec.decode(BridgeFrame.self, from: frame) else {
            inbound.finish()
            return
        }
        inbound.yield(decoded)
    }

    /// The bridge's outstanding receive: answered now with queued frames, or kept until a frame is sent.
    func receive(reply: @escaping @Sendable (Data) -> Void) {
        let ready: Data? = outbound.withLock { queue in
            guard !queue.pending.isEmpty else {
                queue.waiting = reply
                return nil
            }
            defer { queue.pending = Data() }
            return queue.pending
        }
        if let ready {
            reply(ready)
        }
    }

    /// The bridge's first call.
    func ping(reply: @escaping @Sendable () -> Void) {
        reply()
    }

    /// The kernel measurement of 3.5 from the connection's pid, cross-checked against the hello's parent; the
    /// measured parent's exit then ends the frames.
    func peer(for hello: BridgeHello) async -> PeerMeasurement {
        let table = SystemProcessTable()
        guard let record = try? table.process(pid), let code = try? table.code(pid) else {
            return PeerMeasurement(principal: ClientMeasurement.unidentifiable(.unreadable))
        }
        guard code.hardenedRuntime else {
            return PeerMeasurement(principal: ClientMeasurement.unidentifiable(.connectingCodeNotHardened))
        }
        let measurement = ClientMeasurer(table: table, bundles: FileBundleReader()).measure(
            peer: ProcessID(pid: pid, started: record.started), declaredParent: hello.parent)
        if case .measured(let client) = measurement {
            let inbound = inbound
            watch.watch(client.process.pid) { inbound.finish() }
        }
        return PeerMeasurement(principal: measurement)
    }

    /// Queues one frame for the bridge; a bridge that stopped receiving past the bound ends the connection.
    func send(_ frame: AgentFrame) async throws(ConnectionClosed) {
        guard let bytes = try? FrameCodec.encode(frame) else {
            throw ConnectionClosed()
        }
        let delivery: Delivery = outbound.withLock { queue in
            guard !queue.closed else {
                return .closed
            }
            if let waiting = queue.waiting {
                queue.waiting = nil
                return .now(waiting)
            }
            guard queue.pending.count + bytes.count <= Self.queueBound else {
                queue.closed = true
                return .closed
            }
            queue.pending.append(bytes)
            return .queued
        }
        switch delivery {
        case .now(let reply): reply(bytes)
        case .queued: break
        case .closed:
            inbound.finish()
            throw ConnectionClosed()
        }
    }

    /// Sends the close frame; the bridge exits on it, which ends the connection.
    func close(_ reason: CloseReason) async {
        try? await send(.close(reason))
        inbound.finish()
    }
}

/// What a connection holds for its bridge.
private struct OutboundQueue {
    /// Length-prefixed frames not yet received.
    var pending = Data()
    /// The bridge's outstanding receive.
    var waiting: (@Sendable (Data) -> Void)?
    /// Whether the connection ended.
    var closed = false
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
