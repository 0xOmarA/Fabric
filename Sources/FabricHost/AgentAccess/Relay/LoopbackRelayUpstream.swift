internal import FabricMCPRelay
internal import Foundation
internal import Network
internal import Synchronization

/// The test relay's identity (agent access 3.10): written once on the loopback connection before the first frame, read
/// by `HostAccessListener`. It is FabricHost's own type: `BridgeHello` has no such field and the production listener
/// cannot parse it, so a regression there can never start trusting a test identity.
struct HostRelayPreamble: Codable, Sendable, Hashable {
    /// The client's name; the host measures it as `.signed(team: "TESTTEAM01", identifier: name)`.
    let clientName: String
}

/// The relay's upstream in the test host (agent access 3.10): a loopback TCP connection to `HostAccessListener`,
/// carrying the preamble and then the shipped relay's frames, so the third-party client drives the shipped pump.
struct LoopbackRelayUpstream: RelayUpstream {
    /// The listener's port.
    let port: UInt16
    /// The preamble every session starts with.
    let preamble: HostRelayPreamble

    /// Connects and sends the preamble; a refused connection is `unavailable`.
    func connect() async throws(RelayConnectFailure) -> any RelaySession {
        guard let endpointPort = NWEndpoint.Port(rawValue: port) else {
            throw .unavailable
        }
        let connection = NWConnection(host: "127.0.0.1", port: endpointPort, using: .tcp)
        let link = LoopbackLink(connection: connection)
        guard await link.start() else {
            throw .unavailable
        }
        do {
            link.write(try FrameCodec.encode(preamble))
        } catch {
            connection.cancel()
            throw .unavailable
        }
        return LoopbackRelaySession(link: link)
    }
}

/// One relay session over a loopback link.
struct LoopbackRelaySession: RelaySession {
    /// The link.
    let link: LoopbackLink

    /// The agent's frames, decoded from the link's bytes as the pump reads them.
    var frames: AsyncStream<AgentFrame> {
        let decoder = LinkDecoder<AgentFrame>(link: link)
        return AsyncStream(unfolding: { await decoder.next() })
    }

    /// Queues one frame.
    func send(_ frame: BridgeFrame) {
        guard let bytes = try? FrameCodec.encode(frame) else {
            return
        }
        link.write(bytes)
    }

    /// Ends the session.
    func close() {
        link.close()
    }
}

/// A started `NWConnection` whose received bytes arrive on a stream; its callbacks only yield (BB 6.4).
final class LoopbackLink: Sendable {
    /// The connection.
    private let connection: NWConnection
    /// Received bytes; finishes at the end of the connection.
    let received: AsyncStream<Data>
    /// Producer of `received`.
    private let receiver: AsyncStream<Data>.Continuation
    /// State changes.
    private let states: AsyncStream<NWConnection.State>
    /// Producer of `states`.
    private let stateQueue: AsyncStream<NWConnection.State>.Continuation

    /// Wraps a connection that is not started yet.
    init(connection: NWConnection) {
        self.connection = connection
        (received, receiver) = AsyncStream.makeStream(of: Data.self)
        (states, stateQueue) = AsyncStream.makeStream(of: NWConnection.State.self)
    }

    /// Starts the connection and waits until it is ready (`true`) or failed (`false`).
    func start() async -> Bool {
        let queue = stateQueue
        connection.stateUpdateHandler = { state in
            queue.yield(state)
        }
        connection.start(queue: DispatchQueue(label: "fabric-host.loopback"))
        for await state in states {
            switch state {
            case .ready:
                receive()
                return true
            case .failed, .cancelled:
                return false
            case .setup, .preparing, .waiting:
                if case .waiting = state {
                    connection.cancel()
                    return false
                }
            @unknown default:
                return false
            }
        }
        return false
    }

    /// Writes bytes in order.
    func write(_ bytes: Data) {
        connection.send(content: bytes, completion: .idempotent)
    }

    /// Closes the connection and ends the received bytes.
    func close() {
        connection.cancel()
        receiver.finish()
    }

    /// Receives the next bytes and asks again until the connection ends.
    private func receive() {
        let receiver = receiver
        connection.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { [self] data, _, complete, error in
            if let data, !data.isEmpty {
                receiver.yield(data)
            }
            if complete || error != nil {
                receiver.finish()
                return
            }
            receive()
        }
    }
}

/// Cuts a link's bytes into frames of one type, read by one consumer at a time.
actor LinkDecoder<Frame: Decodable & Sendable> {
    /// The bytes.
    private var bytes: AsyncStream<Data>.Iterator
    /// The frame reader.
    private var reader = FrameReader<Frame>()
    /// Frames decoded and not yet taken.
    private var ready: [Frame] = []

    /// A decoder over a link's bytes.
    init(link: LoopbackLink) {
        bytes = link.received.makeAsyncIterator()
    }

    /// The next frame; `nil` at the end of the link or on a malformed frame.
    func next() async -> Frame? {
        while ready.isEmpty {
            var current = bytes
            let next = await current.next(isolation: self)
            bytes = current
            guard let chunk = next else {
                return nil
            }
            guard let frames = try? reader.consume(chunk) else {
                return nil
            }
            ready = frames
        }
        return ready.removeFirst()
    }
}
