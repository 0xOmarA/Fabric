internal import FabricCore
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

    /// Returns once every write so far was processed by the network stack.
    func drained() async {
        await link.drained()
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
    /// Received bytes; finishes at the end of the connection. A tracked stream, so a host task parked reading an idle
    /// client's connection is idle to the host's settle (backbone 3.7), as a request parked at the server is.
    let received: TrackedStream<Data>
    /// Producer of `received`.
    private let receiver: TrackedStream<Data>.Continuation
    /// State changes.
    private let states: AsyncStream<NWConnection.State>
    /// Producer of `states`.
    private let stateQueue: AsyncStream<NWConnection.State>.Continuation
    /// Writes not processed yet, and the releases of tasks waiting for none.
    private let unprocessed = Mutex(UnprocessedWrites())
    /// Tasks waiting until no write is unprocessed.
    private let drains = DrainWaiters()

    /// Wraps a connection that is not started yet.
    init(connection: NWConnection) {
        self.connection = connection
        let bytes = TrackedStream.makeStream(of: Data.self)
        received = bytes.stream
        receiver = bytes.continuation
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

    /// Writes bytes in order; their completion counts them as processed.
    func write(_ bytes: Data) {
        unprocessed.withLock { $0.count += 1 }
        connection.send(content: bytes, completion: .contentProcessed { [self] _ in
            processed()
        })
    }

    /// One write was processed; at none left, every waiting task is released.
    private func processed() {
        let releases: [@Sendable () -> Void] = unprocessed.withLock { writes in
            writes.count -= 1
            guard writes.count == 0 else {
                return []
            }
            defer { writes.releases = [] }
            return writes.releases
        }
        for release in releases {
            release()
        }
    }

    /// Returns once no write is unprocessed, or the link closed.
    func drained() async {
        await drains.wait { release in
            let now: Bool = unprocessed.withLock { writes in
                guard writes.count > 0 else {
                    return true
                }
                writes.releases.append(release)
                return false
            }
            if now {
                release()
            }
        }
    }

    /// Closes the connection and ends the received bytes.
    func close() {
        connection.cancel()
        receiver.finish()
        drains.releaseAll()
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

/// The writes of a link the network stack has not processed yet.
private struct UnprocessedWrites {
    /// How many.
    var count = 0
    /// Releases of tasks waiting until there are none.
    var releases: [@Sendable () -> Void] = []
}

/// Cuts a link's bytes into frames of one type, read by one consumer at a time.
actor LinkDecoder<Frame: Decodable & Sendable> {
    /// The bytes.
    private var bytes: TrackedStream<Data>.Iterator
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
            let next = await current.next()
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
