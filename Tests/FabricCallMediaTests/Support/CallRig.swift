@testable import FabricCallMedia
import FabricCore
import FabricJSON
import FabricTestScratch
import FabricVoIP
import Foundation
import Synchronization

/// Fabric's real call stack against the aiortc call peer: `CallSessionRegistry` (FabricVoIP) driving a
/// `WebRTCCallEngine` with the automated capture policy, signalling through a pipe to `call_peer.py`.
///
/// `run` starts the peer, runs the registry's background work and the pump that hands the peer's call events
/// to the registry as child tasks, runs the test body, then hangs up whatever is left, waits until the registry
/// and the engine hold nothing, and stops the peer, also when the body throws. The pump can be held, so a test
/// decides when the peer's events reach Fabric (glare).
struct CallRig {
    /// Fabric's account.
    static let fabricUser = "@fabric:fabric.test"
    /// The peer's account.
    static let peerUser = "@aiortc:fabric.test"
    /// The room of every call.
    static let roomText = "!call:fabric.test"

    /// The engine under test.
    let engine: WebRTCCallEngine
    /// The session registry over it.
    let registry: CallSessionRegistry
    /// Fabric's signalling path to the peer.
    let sender: PipeSignalSender
    /// The aiortc call peer.
    let peer: CallPeerProcess
    /// Whether the peer's events are handed to the registry.
    let inbound: InboundGate
    /// The room.
    let room: RoomId
    /// The power-activity reason of this rig's engine, unique so `pmset` finds only its assertions.
    let powerReason: String

    /// Runs `body` against a fresh peer and stack; the caller's test needs the `.scratchDirectory` trait.
    static func run<T: Sendable>(_ body: @Sendable (CallRig) async throws -> T) async throws -> T {
        let peer = try CallPeerProcess.launch(user: peerUser, folder: try TestScratch.newFolder(named: "call-peer"))
        let rig: CallRig
        do {
            rig = try await make(peer: peer)
        } catch {
            await peer.stop()
            throw error
        }
        let outcome: Result<T, any Error>
        do {
            outcome = .success(
                try await withThrowingTaskGroup(of: Void.self) { group in
                    group.addTask { await rig.registry.run() }
                    group.addTask { try await rig.pump() }
                    let result: Result<T, any Error>
                    do {
                        result = .success(try await body(rig))
                    } catch {
                        result = .failure(error)
                    }
                    await rig.wind()
                    group.cancelAll()
                    return try result.get()
                })
        } catch {
            outcome = .failure(error)
        }
        await peer.stop()
        return try outcome.get()
    }

    /// The stack over `peer`.
    private static func make(peer: CallPeerProcess) async throws -> CallRig {
        guard let fabric = try? UserId(fabricUser), let room = try? RoomId(roomText) else {
            throw RigFailure.malformed("rig identifiers")
        }
        let reason = "Fabric call test \(UUID().uuidString)"
        let engine = await WebRTCCallEngine(
            configuration: CallMediaConfiguration(captureAccess: .neverRequest, powerActivityReason: reason), time: .system)
        let sender = PipeSignalSender(peer: peer, ownUser: fabricUser)
        let registry = CallSessionRegistry(
            ownUser: fabric, engine: engine, sender: sender, iceServers: NoIceServers(), time: .system)
        return CallRig(engine: engine, registry: registry, sender: sender, peer: peer, inbound: InboundGate(), room: room,
            powerReason: reason)
    }

    /// Hands the peer's `signal` events to the registry in order while the inbound gate is open.
    private func pump() async throws {
        guard let peerID = try? UserId(Self.peerUser) else {
            throw RigFailure.malformed("peer user")
        }
        var next = 0
        while true {
            try await Task.sleep(for: .milliseconds(2))
            guard inbound.isOpen else {
                continue
            }
            for event in peer.events(named: "signal", from: next) {
                next += 1
                let type = try event.decode(String.self, at: "type")
                let content = try event.member("content")
                guard case .signal(let signal) = CallSignal.decode(type: type, content: content, sender: peerID) else {
                    throw RigFailure.malformed("peer signal \(type)")
                }
                await registry.receive(signal, in: room, age: .unknown(.notReportedByServer), sinceReceipt: .zero, joinRule: .notPublic)
            }
        }
    }

    /// Hangs up the room's call and waits until the registry and the engine hold nothing.
    private func wind() async {
        inbound.open()
        try? await sender.release()
        await registry.hangUp(in: room)
        _ = try? await eventually("the registry to release everything", timeout: .seconds(10)) { () -> Bool? in
            let activity = await registry.activity()
            let idle = await engine.resources() == .idle
            return activity.liveSessions == 0 && activity.attachedMedia == 0 && idle ? true : nil
        }
    }

    /// The room's live session, waiting until `matches` holds for its phase.
    func session(_ what: String, timeout: Duration = .seconds(20), where matches: @escaping (CallSessionPhase) -> Bool)
        async throws -> CallSessionSnapshot
    {
        try await eventually(what, timeout: timeout) { () -> CallSessionSnapshot? in
            await registry.sessions().first { $0.call.room == room && matches($0.phase) }
        }
    }

    /// The media session of the room's live session once it has one.
    func mediaSession() async throws -> MediaSessionID {
        try await eventually("a media session", timeout: .seconds(10)) { () -> MediaSessionID? in
            await registry.sessions().first { $0.call.room == room }?.phase.mediaSession
        }
    }

    /// Waits for the peer's call to reach `phase` and returns its description.
    func peerCall(in phase: String, timeout: Duration = .seconds(20)) async throws -> JSONView {
        try await eventually("the peer call to be \(phase)", timeout: timeout) { () -> JSONView? in
            let state = try await peer.send("state")
            guard let call = state[JSONKey("call")], !call.isNull, try call.decode(String.self, at: "phase") == phase else {
                return nil
            }
            return call
        }
    }

    /// The instant the first remote frame of `media` arrives at a probe attached now.
    func firstRemoteFrame(of media: MediaSessionID, timeout: Duration = .seconds(20)) async throws -> ContinuousClock.Instant {
        let frames = try await engine.remoteVideoFrames(of: media)
        return try await withThrowingTaskGroup(of: ContinuousClock.Instant.self) { group in
            group.addTask {
                for await _ in frames {
                    return .now
                }
                throw RigFailure.timedOut("a remote frame before the session ended")
            }
            group.addTask {
                try await Task.sleep(for: timeout)
                throw RigFailure.timedOut("a remote frame")
            }
            guard let first = try await group.next() else {
                throw RigFailure.timedOut("a remote frame")
            }
            group.cancelAll()
            return first
        }
    }

    /// Collects `count` remote frames whose counter reads, from a probe attached to `media`.
    func readableFrames(_ count: Int, of media: MediaSessionID, timeout: Duration = .seconds(20)) async throws -> [UInt16] {
        let frames = try await engine.remoteVideoFrames(of: media)
        return try await withThrowingTaskGroup(of: [UInt16].self) { group in
            group.addTask {
                var counters: [UInt16] = []
                for await frame in frames {
                    if case .counter(let counter) = frame.counter {
                        counters.append(counter)
                    }
                    if counters.count >= count {
                        break
                    }
                }
                return counters
            }
            group.addTask {
                try await Task.sleep(for: timeout)
                throw RigFailure.timedOut("\(count) readable remote frames")
            }
            guard let first = try await group.next() else {
                throw RigFailure.timedOut("\(count) readable remote frames")
            }
            group.cancelAll()
            return first
        }
    }
}

/// Whether the rig's pump hands the peer's events to the registry.
final class InboundGate: Sendable {
    /// Open or held.
    private let state = Mutex(Flow.open)

    /// An open gate.
    init() {}

    /// Whether events flow.
    var isOpen: Bool {
        state.withLock { $0 == .open }
    }

    /// Stops the flow.
    func hold() {
        state.withLock { $0 = .held }
    }

    /// Restarts the flow.
    func open() {
        state.withLock { $0 = .open }
    }
}

/// Whether events flow through a gate.
private enum Flow: Sendable {
    /// They flow.
    case open
    /// They wait.
    case held
}

/// No STUN or TURN: loopback calls use host candidates only (ES 4.2, TURN is a weaker oracle).
struct NoIceServers: IceServerSource {
    /// None.
    func iceServers() async -> [IceServer] {
        []
    }
}
