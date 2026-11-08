import FabricAPI
import FabricNet
import Foundation
import Synchronization

/// The requests each `HostRig` member put on the wire, as `METHOD path` in send order (backbone 9.1 "Agent idle
/// wakeups"; PN 1.15): the rig's server logs every request but not which member sent it, and the idle checks count
/// the owner's requests and the non-owner's apart. A member launched through `transport(over:)` hands every request
/// to its own rig wire at once, so the log adds no wait the rig does not track.
///
/// ```swift
/// let requests = MemberRequests()
/// let agent = try await rig.launch(.agent, [], through: { requests.transport(over: $0) })
/// #expect(requests.sent(by: agent.name).isEmpty)
/// ```
final class MemberRequests: Sendable {
    /// The requests by member name.
    private let state = Mutex([String: [String]]())

    /// An empty log.
    init() {}

    /// `wire`, recording each request under its member's name before handing it on.
    func transport(over wire: RigMemberWire) -> any HTTPTransport {
        LoggedMemberWire(wire: wire, log: self)
    }

    /// The requests `member` sent so far, oldest first.
    func sent(by member: String) -> [String] {
        state.withLock { $0[member] ?? [] }
    }

    /// Records `request` of `member`.
    fileprivate func record(_ request: TransportRequest, of member: String) {
        let line = "\(request.method.rawValue) \(request.url.path(percentEncoded: true))"
        state.withLock { $0[member, default: []].append(line) }
    }
}

/// A member's rig wire that records each request in a `MemberRequests` first.
private struct LoggedMemberWire: HTTPTransport {
    /// The member's rig wire.
    let wire: RigMemberWire
    /// The log.
    let log: MemberRequests

    /// Records `request`, then hands it to the rig's wire.
    func start(_ request: TransportRequest, observer: any TransportObserver) -> any TransportHandle {
        log.record(request, of: wire.member)
        return wire.start(request, observer: observer)
    }

    /// Nothing is pooled.
    func flushConnections() async {}
}
