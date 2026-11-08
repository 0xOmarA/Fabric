import FabricCore
import FabricJSON
package import FabricMCPRelay
import Foundation
import os

/// Serves one connection in both MCP eras (agent access 3.3, 3.6, 3.7).
///
/// Every inbound line is acknowledged before it is acted on, on the same ordered connection that carries its answer:
/// `retain` for lines that rebuild state after a reconnect (`initialize`, listen requests, legacy subscriptions),
/// `onDrop` with a precomputed answer for every other request, `received` for the rest. The era is decided per message:
/// a request whose `_meta` names a protocol version is modern and served statelessly, `initialize` creates the legacy
/// session, and every other request uses that session. Answers settle their request in the same frame, so a drop
/// never leaves a request answered twice or not at all.
package actor ConnectionServer {
    /// The transport.
    let connection: any MCPConnection
    /// The server.
    let handler: any MCPHandler
    /// The bounds.
    let limits: MCPLimits
    /// The connection's number in this process.
    let number: Int
    /// Decides whether a measured peer is served.
    let admit: @Sendable (PeerContext) async -> ConnectionAdmission
    /// Told once when a served connection has ended, so the admission's per-client counts give its slot back (12.2).
    let release: @Sendable (PeerContext) async -> Void
    /// Server info, read once.
    var info = ServerInfo(name: "fabric", title: "Fabric", version: "0")
    /// The writer's queue.
    let outbound: TrackedStream<Outbound>.Continuation
    /// The writer's input.
    private let outboundItems: TrackedStream<Outbound>
    /// Who is on the connection, once the hello was measured.
    var context: PeerContext?
    /// The line being assembled.
    private var pending: PendingLine?
    /// The legacy session, once `initialize` arrived.
    var legacy: LegacySession?
    /// Open listen streams by request id.
    var listens: [RPCID: ListenStream] = [:]
    /// Requests in flight by id.
    var inFlight: [RPCID: InFlight] = [:]
    /// Retained lines and their bytes.
    var retained: [LineSequence: Int] = [:]
    /// Legacy elicitations awaiting the client's answer.
    var elicitations: [RPCID: PendingElicitation] = [:]
    /// The number of the next `elicitation/create`.
    var nextElicitation = 1
    /// Work for the connection's task group.
    let work: TrackedStream<ConnectionWork>.Continuation
    /// The task group's input.
    private let workItems: TrackedStream<ConnectionWork>
    /// The connection's file transfers, whose answers the intake routes back (7.7).
    let files: ConnectionTransfers
    /// Where the connection's transfers are listed while it is served.
    private let directory: BridgeTransferDirectory

    /// A server for one connection, whose file transfers are listed in `directory` while it is served; `release` hears
    /// once that a connection `admit` served has ended.
    package init(
        connection: any MCPConnection, handler: any MCPHandler, limits: MCPLimits, number: Int,
        transfers directory: BridgeTransferDirectory = BridgeTransferDirectory(),
        admit: @escaping @Sendable (PeerContext) async -> ConnectionAdmission,
        release: @escaping @Sendable (PeerContext) async -> Void = { _ in }
    ) {
        self.connection = connection
        self.handler = handler
        self.limits = limits
        self.number = number
        self.admit = admit
        self.release = release
        /// The writer's queue, both ends.
        let outboundPair = TrackedStream<Outbound>.makeStream()
        (outboundItems, outbound) = (outboundPair.stream, outboundPair.continuation)
        /// The work queue, both ends.
        let workPair = TrackedStream<ConnectionWork>.makeStream()
        (workItems, work) = (workPair.stream, workPair.continuation)
        /// The writer's queue, which the transfers' frames join so they keep the connection's order.
        let queue = outboundPair.continuation
        files = ConnectionTransfers { frame in queue.yield(.frame(frame)) }
        self.directory = directory
    }

    /// Serves until the peer goes away; every task of the connection ends with it. The writer, the intake and each
    /// piece of work are children of a tracked discarding group in the caller's activity, and the queues between them
    /// are tracked streams (backbone 3.7), so a tracked caller sees each line's work reach its next wait. A served
    /// connection's `release` runs once after all of them ended.
    package func run() async {
        await withTrackedDiscardingTaskGroup(in: Activity.current) { group in
            group.addTask("mcp.write") { await self.write() }
            group.addTask("mcp.intake") { await self.intake() }
            for await item in workItems {
                group.addTask("mcp.work") { await self.perform(item) }
            }
            group.cancelAll()
        }
        if let context {
            await release(context)
        }
    }

    /// Reads frames until the peer goes away, then stops everything the connection started. The peer is measured once,
    /// at the first frame, which must be the hello: anything before it, and a second hello, close the connection, so
    /// nothing the peer sends later can re-measure it or change its mode or relay identity (3.5; AA-T27).
    private func intake() async {
        frames: for await frame in connection.frames {
            switch frame {
            case .hello(let hello):
                guard context == nil else {
                    Log.agentAccess.error("connection \(self.number, privacy: .public) sent a second hello")
                    await connection.close(.unidentifiable)
                    break frames
                }
                guard await open(hello) else {
                    break frames
                }
            case .lineChunk(let seq, let bytes):
                appendChunk(seq, bytes)
            case .lineEnd(let seq):
                guard let line = pending, line.seq == seq else {
                    handle(seq: seq, bytes: [], replay: .live)
                    continue
                }
                pending = nil
                if line.overLong {
                    abandoned(seq)
                } else {
                    handle(seq: seq, bytes: line.bytes, replay: .live)
                }
            case .lineAbandoned(let seq):
                pending = nil
                abandoned(seq)
            case .replay(let seq, let bytes, let note):
                handle(seq: seq, bytes: Array(bytes), replay: .replayed(note))
            case .fileStat(let transfer, let stat):
                files.receive(.stat(stat), for: transfer)
                continue
            case .fileChunk(let transfer, let bytes):
                files.receive(.chunk(bytes), for: transfer)
                continue
            case .fileEnd(let transfer, let size):
                files.receive(.end(size: size), for: transfer)
                continue
            case .fileRefused(let transfer, let reason):
                files.receive(.refused(reason), for: transfer)
                continue
            }
            if context == nil {
                break
            }
        }
        shutDown()
    }

    /// Measures the peer and asks whether it is served; a refused or unsupported peer is closed.
    private func open(_ hello: BridgeHello) async -> Bool {
        guard hello.version == BridgeHello.currentVersion else {
            await connection.close(.unsupportedVersion)
            return false
        }
        let peer = await connection.peer(for: hello)
        let context = PeerContext(principal: peer, mode: hello.mode, relay: hello.relay, connection: number)
        switch await admit(context) {
        case .serve:
            self.context = context
            directory.list(files, as: number)
            info = await handler.describe(for: context).info
            Log.agentAccess.info("connection \(self.number, privacy: .public) opened")
            return true
        case .close(let reason):
            await connection.close(reason)
            return false
        }
    }

    /// Adds a chunk to the line being assembled, past the bound only counting.
    private func appendChunk(_ seq: LineSequence, _ bytes: Data) {
        if pending?.seq != seq {
            pending = PendingLine(seq: seq, bytes: [], overLong: false)
        }
        guard var line = pending else {
            return
        }
        if line.overLong || line.bytes.count + bytes.count > limits.inboundLineBytes {
            line.overLong = true
            line.bytes = []
        } else {
            line.bytes += bytes
        }
        pending = line
    }

    /// A line over the inbound bound: an id-less `-32600`, or on a 2025-06-18 session, which has no conformant
    /// id-less answer, the session is closed so the client sees a failure rather than a hang (3.7).
    private func abandoned(_ seq: LineSequence) {
        outbound.yield(.frame(.received(seq: seq)))
        if legacy?.revision == .legacyJune {
            work.yield(.close(.lineTooLong))
            return
        }
        respondNow(nil, MCPFault(code: .invalidRequest, message: "The message is longer than Fabric accepts."))
    }

    /// Ends every stream, request and wait of the connection.
    private func shutDown() {
        for stream in listens.values {
            stream.stop.fire()
        }
        for request in inFlight.values {
            request.stop.fire()
        }
        legacy?.stop.fire()
        directory.remove(number)
        files.close()
        for elicitation in elicitations.values {
            elicitation.answer.resume(returning: .cancelled)
        }
        elicitations = [:]
        listens = [:]
        inFlight = [:]
        outbound.finish()
        work.finish()
        if context != nil {
            Log.agentAccess.info("connection \(self.number, privacy: .public) closed")
        }
    }

    /// Sends queued frames and lines in order, cutting lines longer than a chunk.
    private func write() async {
        for await item in outboundItems {
            do {
                switch item {
                case .frame(let frame):
                    try await connection.send(frame)
                case .line(let bytes, let settles):
                    try await sendLine(bytes, settles: settles)
                }
            } catch {
                break
            }
        }
    }

    /// One line as a single frame or as chunks ended by `lineEnd`.
    private func sendLine(_ bytes: [UInt8], settles: LineSequence?) async throws(ConnectionClosed) {
        guard bytes.count > limits.chunkBytes else {
            try await connection.send(.line(bytes: Data(bytes), settles: settles))
            return
        }
        var offset = 0
        while offset < bytes.count {
            let end = min(bytes.count, offset + limits.chunkBytes)
            try await connection.send(.lineChunk(bytes: Data(bytes[offset..<end])))
            offset = end
        }
        try await connection.send(.lineEnd(settles: settles))
    }

    /// Queues an answer that needs no drop answer (the line was acknowledged with `received` or `retain`), holding it
    /// to the outbound bound.
    func respondNow(_ id: RPCID?, _ fault: MCPFault) {
        outbound.yield(.line(Wire.error(id: id, fault), settles: nil))
    }

    /// Queues the answer of request `seq`, settling its drop answer in the same frame. An answer past the outbound
    /// bound is refused before it is written and replaced by `-31007`.
    func answer(_ bytes: [UInt8], id: RPCID, settling seq: LineSequence?) {
        guard bytes.count <= limits.outboundLineBytes else {
            Log.agentAccess.error("an answer passed the outbound bound: \(bytes.count, privacy: .public) bytes")
            let fault = MCPFault(code: .tooLarge, message: "The result is larger than Fabric sends.", data: ["code": "result_too_large"])
            outbound.yield(.line(Wire.error(id: id, fault), settles: seq))
            return
        }
        outbound.yield(.line(bytes, settles: seq))
    }

    /// Queues a notification.
    func notify(_ method: String, _ params: JSONObject) {
        outbound.yield(.line(Wire.notification(method, params: params), settles: nil))
    }
}

/// Whether a measured peer is served (agent access 3.4, 12.2): the handler's side decides, from the measurement,
/// whether agent access is on and whether the connection bounds allow it.
package enum ConnectionAdmission: Sendable {
    /// Serve the connection.
    case serve
    /// Close it with this reason.
    case close(CloseReason)

    /// A connection past a connection bound (12.2), for handlers that do not link the bridge's frames.
    package static let overConnectionBound = ConnectionAdmission.close(.tooManyConnections)
}

/// Whether a line is live or a replay of a retained line after a reconnect.
enum LineOrigin: Sendable {
    /// Typed by the client now.
    case live
    /// Sent again by the bridge, with the agent's note.
    case replayed(RelayNote?)
}

/// Work the connection's task group runs.
enum ConnectionWork: Sendable {
    /// A request the handler answers.
    case request(IncomingRequest, RequestPeer, LineSequence, CancelSignal)
    /// A listen stream's feed.
    case listen(RPCID, ChangeInterest, CancelSignal, ResumeAnnouncement)
    /// A legacy session's feed.
    case legacyFeed(ProtocolRevision, CancelSignal, ResumeAnnouncement)
    /// Close the connection.
    case close(CloseReason)
}

/// What a feed restored after a reconnect announces first (agent access 3.3).
enum ResumeAnnouncement: Sendable {
    /// A fresh feed announces nothing.
    case nothing
    /// One `resources/updated` per URI, then the list changes asked for.
    case restored(uris: [String], lists: Set<ListKind>)
}
