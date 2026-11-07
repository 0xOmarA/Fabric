package import FabricNet
import Foundation
internal import Synchronization

/// A gate between a process's coordinator and its wire that no activity tracks, for the tests of the rest rule
/// (CR-W13-168): while closed it holds every request for one path, and `open()` hands the held ones on to their wire
/// from the calling task. It stands for a hand-off FabricNet's activity does not count (a callback, a detached task),
/// which BB 3.7 rules out in production: the coordinator's exchange is on the wire while its request has not reached
/// the server, so a rig or a crash-matrix Mac that rests then must fail. Requests for other paths, and every request
/// while it is open, go straight on.
///
/// ```swift
/// let gate = HandOffGate()
/// let app = try await life.launch(.app, through: { gate.transport(over: $0) })
/// gate.close(holding: "/_matrix/client/v3/sync")
/// // ... a settle now fails: one exchange more on the wire than the server holds
/// #expect(gate.open() == 1)
/// ```
package final class HandOffGate: Sendable {
    /// Which requests it holds, and what it holds.
    private let state = Mutex(HandOffGateState())

    /// An open gate.
    package init() {}

    /// A process's transport through the gate, over `wire`, the transport the process would use without it.
    package func transport(over wire: any HTTPTransport) -> any HTTPTransport {
        GatedTransport(gate: self, wire: wire)
    }

    /// Holds every later request for `path` (percent-encoded, as on the wire) until `open()`; others pass.
    package func close(holding path: String) {
        state.withLock { $0.holding = .path(path) }
    }

    /// The requests held now.
    package var heldCount: Int {
        state.withLock { $0.held.count }
    }

    /// Opens the gate and hands every held request on to its wire from the calling task, oldest first; returns how many.
    package func open() -> Int {
        let held = state.withLock { state -> [GatedRequest] in
            state.holding = .nothing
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
        let handle = GatedHandle()
        let holding = state.withLock { state -> Bool in
            guard case .path(let path) = state.holding, request.url.path(percentEncoded: true) == path else {
                return false
            }
            state.held.append(GatedRequest(request: request, observer: observer, wire: wire, handle: handle))
            return true
        }
        if !holding {
            handle.started(wire.start(request, observer: observer))
        }
        return handle
    }
}

/// Which requests a `HandOffGate` holds.
private enum GateHolding {
    /// None: it is open.
    case nothing
    /// Those for this path.
    case path(String)
}

/// What a `HandOffGate` holds.
private struct HandOffGateState {
    /// Open until closed.
    var holding = GateHolding.nothing
    /// The requests held, oldest first.
    var held: [GatedRequest] = []
}

/// A request a gate holds, with the wire it goes on to.
private struct GatedRequest: Sendable {
    /// The request.
    let request: TransportRequest
    /// FabricNet's exchange, which hears the reply.
    let observer: any TransportObserver
    /// The wire it goes on to.
    let wire: any HTTPTransport
    /// The handle FabricNet holds.
    let handle: GatedHandle
}

/// A process's transport through a `HandOffGate`.
private struct GatedTransport: HTTPTransport {
    /// The gate.
    let gate: HandOffGate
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
private final class GatedHandle: TransportHandle {
    /// The wire's handle, once the request went on, and whether FabricNet cancelled first.
    private let state = Mutex(GatedHandleState())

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
private struct GatedHandleState {
    /// The wire's handle, once the request went on.
    var inner: (any TransportHandle)?
    /// Whether FabricNet cancelled.
    var cancelled = false
}
