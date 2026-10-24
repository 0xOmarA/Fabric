internal import FabricMCPRelay
internal import Foundation
internal import Synchronization

/// The bridge's upstream (agent access 3.2): an `NSXPCConnection` to the agent's Mach service, which launchd starts on
/// lookup, with the bridge's requirement on Fabric. A connection is answered by one `ping` before it is a session: a
/// missing service is `unavailable`, a failed requirement `unverified`.
struct XPCRelayUpstream: RelayUpstream {
    /// `<bundle id>.mcp`.
    let service: String
    /// The requirement on the agent.
    let requirement: String

    /// Looks the service up and pings it.
    func connect() async throws(RelayConnectFailure) -> any RelaySession {
        let session = XPCRelaySession(service: service, requirement: requirement)
        switch await session.ping() {
        case .answered:
            session.startReceiving()
            return session
        case .unverified:
            session.close()
            throw .unverified
        case .unavailable:
            session.close()
            throw .unavailable
        }
    }
}

/// One session with the agent: frames out one call each, frames in through one outstanding `receive`.
final class XPCRelaySession: RelaySession, Sendable {
    /// The connection, created inside its lock.
    private let connection = Mutex<NSXPCConnection?>(nil)
    /// The agent's frame bodies as they arrive.
    private let bodies: AsyncStream<Data>
    /// Producer of `bodies`.
    private let receiver: AsyncStream<Data>.Continuation
    /// Cuts bodies into frames for the pump.
    private let decoder: BodyDecoder

    /// A connection to `service`, resumed, requiring `requirement` of the agent.
    init(service: String, requirement: String) {
        (bodies, receiver) = AsyncStream.makeStream(of: Data.self)
        decoder = BodyDecoder(bodies: bodies)
        let receiver = receiver
        connection.withLock { stored in
            let connection = NSXPCConnection(machServiceName: service, options: [])
            connection.setCodeSigningRequirement(requirement)
            connection.remoteObjectInterface = AgentAccessInterfaces.agentEnd()
            connection.invalidationHandler = { receiver.finish() }
            connection.interruptionHandler = { receiver.finish() }
            connection.resume()
            stored = connection
        }
    }

    /// The agent's frames; finishes when the session drops.
    var frames: AsyncStream<AgentFrame> {
        let decoder = decoder
        return AsyncStream(unfolding: { await decoder.next() })
    }

    /// The first call: whether the agent answers, and if not, why.
    func ping() async -> PingOutcome {
        let answer = PingAnswer()
        return await withCheckedContinuation { continuation in
            answer.install(continuation)
            connection.withLock { stored in
                let proxy = stored?.remoteObjectProxyWithErrorHandler { error in
                    let code = (error as NSError).code
                    answer.finish(code == NSXPCConnectionCodeSigningRequirementFailure ? .unverified : .unavailable)
                } as? any AgentAccessAgentEnd
                guard let proxy else {
                    answer.finish(.unavailable)
                    return
                }
                proxy.ping { answer.finish(.answered) }
            }
        }
    }

    /// Keeps one `receive` outstanding; each answer's bodies go to the pump in order, and the answer asks again.
    func startReceiving() {
        let receiver = receiver
        connection.withLock { stored in
            guard let proxy = stored?.remoteObjectProxyWithErrorHandler({ _ in receiver.finish() }) as? any AgentAccessAgentEnd else {
                receiver.finish()
                return
            }
            proxy.receive { [weak self] data in
                receiver.yield(data)
                self?.startReceiving()
            }
        }
    }

    /// Delivers one frame body.
    func send(_ frame: BridgeFrame) {
        guard let bytes = try? FrameCodec.encode(frame) else {
            return
        }
        connection.withLock { stored in
            let proxy = stored?.remoteObjectProxy as? any AgentAccessAgentEnd
            proxy?.deliver(bytes.dropFirst(4))
        }
    }

    /// Ends the session.
    func close() {
        connection.withLock { $0?.invalidate() }
        receiver.finish()
    }
}

/// How the first call went.
enum PingOutcome: Sendable {
    /// The agent answered.
    case answered
    /// Something answered the name but failed the requirement.
    case unverified
    /// Nothing answered.
    case unavailable
}

/// The first answer of a ping, delivered once.
private final class PingAnswer: Sendable {
    /// The state.
    private let state = Mutex<State>(.waiting)

    /// Where the answer is.
    private enum State {
        /// Nothing yet.
        case waiting
        /// Waiting for an answer.
        case installed(CheckedContinuation<PingOutcome, Never>)
        /// The answer came first.
        case early(PingOutcome)
        /// Delivered.
        case done
    }

    /// Installs the continuation.
    func install(_ continuation: CheckedContinuation<PingOutcome, Never>) {
        let early: PingOutcome? = state.withLock { state in
            guard case .early(let outcome) = state else {
                state = .installed(continuation)
                return nil
            }
            state = .done
            return outcome
        }
        if let early {
            continuation.resume(returning: early)
        }
    }

    /// Delivers the answer once.
    func finish(_ outcome: PingOutcome) {
        let waiting: CheckedContinuation<PingOutcome, Never>? = state.withLock { state in
            switch state {
            case .waiting:
                state = .early(outcome)
                return nil
            case .installed(let continuation):
                state = .done
                return continuation
            case .early, .done:
                return nil
            }
        }
        waiting?.resume(returning: outcome)
    }
}

/// Cuts the agent's answers, each one or more length-prefixed bodies, into frames.
private actor BodyDecoder {
    /// The answers.
    private var bodies: AsyncStream<Data>.Iterator
    /// The cutter.
    private var cutter = FrameBodies()
    /// Frames ready.
    private var ready: [AgentFrame] = []

    /// A decoder over the answers.
    init(bodies: AsyncStream<Data>) {
        self.bodies = bodies.makeAsyncIterator()
    }

    /// The next frame; `nil` when the session dropped or a frame did not decode.
    func next() async -> AgentFrame? {
        while ready.isEmpty {
            var current = bodies
            let next = await current.next(isolation: self)
            bodies = current
            guard let chunk = next, let cut = try? cutter.consume(chunk) else {
                return nil
            }
            for body in cut {
                guard let frame = try? FrameCodec.decode(AgentFrame.self, from: body) else {
                    return nil
                }
                ready.append(frame)
            }
        }
        return ready.removeFirst()
    }
}
