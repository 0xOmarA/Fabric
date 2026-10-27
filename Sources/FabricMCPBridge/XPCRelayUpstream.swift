internal import FabricMCPRelay
internal import Foundation
internal import Synchronization

/// The bridge's upstream (agent access 3.2): an `NSXPCConnection` to the agent's Mach service, which launchd starts on
/// lookup, with the bridge's requirement on Fabric. A connection is answered by one `ping` before it is a session: a
/// missing service is `unavailable`, a failed requirement `unverified`. A registered service whose agent never checks
/// in never answers the ping, so the pump cancels the lookup at the end of its window, which closes the connection.
struct XPCRelayUpstream: RelayUpstream {
    /// `<bundle id>.mcp`.
    let service: String
    /// The requirement on the agent.
    let requirement: String

    /// Looks the service up and pings it; a cancelled lookup is `unavailable` at once.
    func connect() async throws(RelayConnectFailure) -> any RelaySession {
        let session = XPCRelaySession(service: service, requirement: requirement)
        let outcome = await withTaskCancellationHandler {
            await session.ping()
        } onCancel: {
            session.abandonPing()
        }
        switch outcome {
        case .answered where !Task.isCancelled:
            session.startReceiving()
            return session
        case .answered, .unavailable:
            session.close()
            throw .unavailable
        case .unverified:
            session.close()
            throw .unverified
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
    /// The answer of the first call.
    private let pingAnswer = OneAnswer<PingOutcome>()
    /// Tasks waiting for the frames sent so far to leave the process.
    private let drains = DrainWaiters()

    /// A connection to `service`, resumed, requiring `requirement` of the agent.
    init(service: String, requirement: String) {
        (bodies, receiver) = AsyncStream.makeStream(of: Data.self)
        decoder = BodyDecoder(bodies: bodies)
        let receiver = receiver
        connection.withLock { stored in
            let connection = NSXPCConnection(machServiceName: service, options: [])
            connection.setCodeSigningRequirement(requirement)
            connection.remoteObjectInterface = AgentAccessInterfaces.agentEnd()
            let drains = drains
            connection.invalidationHandler = {
                receiver.finish()
                drains.releaseAll()
            }
            connection.interruptionHandler = {
                receiver.finish()
                drains.releaseAll()
            }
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
        let answer = pingAnswer
        return await answer.wait {
            connection.withLock { stored in
                let proxy = stored?.remoteObjectProxyWithErrorHandler { error in
                    let code = (error as NSError).code
                    answer.give(code == NSXPCConnectionCodeSigningRequirementFailure ? .unverified : .unavailable)
                } as? any AgentAccessAgentEnd
                guard let proxy else {
                    answer.give(.unavailable)
                    return
                }
                proxy.ping { answer.give(.answered) }
            }
        }
    }

    /// Ends a ping nobody answered: the lookup's window ended.
    func abandonPing() {
        pingAnswer.give(.unavailable)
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

    /// Returns once the frames sent so far have left the process: a send barrier, released early when the connection
    /// ends.
    func drained() async {
        await drains.wait { release in
            connection.withLock { stored in
                guard let stored else {
                    release()
                    return
                }
                stored.scheduleSendBarrierBlock(release)
            }
        }
    }

    /// Ends the session.
    func close() {
        connection.withLock { $0?.invalidate() }
        receiver.finish()
        drains.releaseAll()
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
