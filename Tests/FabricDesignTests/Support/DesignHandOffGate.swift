import FabricNet
import Foundation
import Synchronization

/// A gate between a design scene's process and its worlds that no activity tracks, for the test of the scene's rest
/// rule (BB 3.7, CR-W13-168): while closed it holds every request for one path, and `open()` hands the held ones on to
/// their wire from the calling task. It stands for a hand-off FabricNet's activity does not count (a callback, a
/// detached task): FabricNet's exchange is on the wire while its request has not reached a world, so the scene must not
/// call that rest. Requests for other paths, and every request while it is open, go straight on. This target does not
/// link FabricTestDoubles, so it keeps its own copy of `HandOffGate`.
///
/// ```swift
/// let gate = DesignHandOffGate()
/// let run = try await DesignScene.run(handOff: { gate.transport(over: $0) }) { scene in ... }
/// ```
final class DesignHandOffGate: Sendable {
    /// Which path it holds, and what it holds.
    private let state = Mutex(DesignGateState())

    /// An open gate.
    init() {}

    /// The process's transport through the gate, over `wire`, the transport the process would use without it.
    func transport(over wire: any HTTPTransport) -> any HTTPTransport {
        DesignGatedTransport(gate: self, wire: wire)
    }

    /// Holds every later request for `path` (percent-encoded, as on the wire) until `open()`; others pass.
    func close(holding path: String) {
        state.withLock { $0.holding = path }
    }

    /// The requests held now.
    var heldCount: Int {
        state.withLock { $0.held.count }
    }

    /// Opens the gate and hands every held request on to its wire from the calling task, oldest first; how many.
    func open() -> Int {
        let held = state.withLock { state -> [DesignGatedRequest] in
            state.holding = nil
            defer { state.held = [] }
            return state.held
        }
        for request in held {
            request.handle.started(request.wire.start(request.request, observer: request.observer))
        }
        return held.count
    }

    /// Hands `request` to `wire` now, or holds it while the gate holds its path.
    fileprivate func start(_ request: TransportRequest, observer: any TransportObserver, wire: any HTTPTransport) -> any TransportHandle {
        let handle = DesignGatedHandle()
        let holding = state.withLock { state -> Bool in
            guard let path = state.holding, request.url.path(percentEncoded: true) == path else {
                return false
            }
            state.held.append(DesignGatedRequest(request: request, observer: observer, wire: wire, handle: handle))
            return true
        }
        if !holding {
            handle.started(wire.start(request, observer: observer))
        }
        return handle
    }
}

/// What a `DesignHandOffGate` holds.
private struct DesignGateState {
    /// The path it holds, nil while open.
    var holding: String?
    /// The requests held, oldest first.
    var held: [DesignGatedRequest] = []
}

/// A request a gate holds, with the wire it goes on to.
private struct DesignGatedRequest: Sendable {
    /// The request.
    let request: TransportRequest
    /// FabricNet's exchange, which hears the reply.
    let observer: any TransportObserver
    /// The wire it goes on to.
    let wire: any HTTPTransport
    /// The handle FabricNet holds.
    let handle: DesignGatedHandle
}

/// A process's transport through a `DesignHandOffGate`.
private struct DesignGatedTransport: HTTPTransport {
    /// The gate.
    let gate: DesignHandOffGate
    /// The wire behind it.
    let wire: any HTTPTransport

    /// Hands `request` to the gate.
    func start(_ request: TransportRequest, observer: any TransportObserver) -> any TransportHandle {
        gate.start(request, observer: observer, wire: wire)
    }

    /// Flushes the wire's idle connections.
    func flushConnections() async {
        await wire.flushConnections()
    }
}

/// The handle of a gated request: cancels the wire's handle once the request went on, or as it goes on when FabricNet
/// cancelled it while held.
private final class DesignGatedHandle: TransportHandle {
    /// The wire's handle, once the request went on, and whether FabricNet cancelled first.
    private let state = Mutex(DesignGatedHandleState())

    /// A handle of a request not yet sent on.
    init() {}

    /// The request went on with `handle`; a cancellation that came first cancels it now.
    func started(_ handle: any TransportHandle) {
        let cancelled = state.withLock { state -> Bool in
            state.inner = handle
            return state.cancelled
        }
        if cancelled {
            handle.cancel()
        }
    }

    /// Cancels the request on the wire, or once it goes on.
    func cancel() {
        let inner = state.withLock { state -> (any TransportHandle)? in
            state.cancelled = true
            return state.inner
        }
        inner?.cancel()
    }
}

/// A gated handle's state.
private struct DesignGatedHandleState {
    /// The wire's handle, once the request went on.
    var inner: (any TransportHandle)?
    /// Whether FabricNet cancelled.
    var cancelled = false
}
