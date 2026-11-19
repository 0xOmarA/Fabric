import FabricAPI
import FabricNet
import Foundation
import Synchronization

/// The requests each `HostRig` member put on the wire, as `METHOD path` in send order (backbone 9.1 "Agent idle
/// wakeups"; PN 1.15): the rig's server logs every request but not which member sent it, and the idle checks count
/// the owner's requests and the non-owner's apart. It also keeps, per member, the most `/sync` requests that were on
/// the wire at one moment, from each one's start to its completion (ES-B12: an owner keeps one long poll open). A member
/// launched through `transport(over:)` hands every request to its own rig wire at once, so the log adds no wait the rig
/// does not track.
///
/// ```swift
/// let requests = MemberRequests()
/// let agent = try await rig.launch(.agent, [], through: { requests.transport(over: $0) })
/// #expect(requests.sent(by: agent.name).isEmpty)
/// #expect(requests.mostSyncsAtOnce(by: agent.name) <= 1)
/// ```
final class MemberRequests: Sendable {
    /// What the log holds.
    private struct State {
        /// The requests by member name.
        var sent: [String: [String]] = [:]
        /// The `/sync` requests on the wire now, by member name.
        var syncsOpen: [String: Int] = [:]
        /// The most `/sync` requests on the wire at one moment, by member name.
        var mostSyncs: [String: Int] = [:]
    }

    /// The log.
    private let state = Mutex(State())

    /// An empty log.
    init() {}

    /// `wire`, recording each request under its member's name before handing it on.
    func transport(over wire: RigMemberWire) -> any HTTPTransport {
        LoggedMemberWire(wire: wire, log: self)
    }

    /// The requests `member` sent so far, oldest first.
    func sent(by member: String) -> [String] {
        state.withLock { $0.sent[member] ?? [] }
    }

    /// The most `/sync` requests `member` had on the wire at one moment so far.
    func mostSyncsAtOnce(by member: String) -> Int {
        state.withLock { $0.mostSyncs[member] ?? 0 }
    }

    /// Records `request` of `member`; true when it is a `/sync`, which is open until `syncEnded(of:)`.
    fileprivate func record(_ request: TransportRequest, of member: String) -> Bool {
        let path = request.url.path(percentEncoded: true)
        let sync = path.hasSuffix("/sync")
        state.withLock { state in
            state.sent[member, default: []].append("\(request.method.rawValue) \(path)")
            if sync {
                let open = state.syncsOpen[member, default: 0] + 1
                state.syncsOpen[member] = open
                state.mostSyncs[member] = max(state.mostSyncs[member] ?? 0, open)
            }
        }
        return sync
    }

    /// A `/sync` of `member` completed.
    fileprivate func syncEnded(of member: String) {
        state.withLock { $0.syncsOpen[member, default: 1] -= 1 }
    }
}

/// A member's rig wire that records each request in a `MemberRequests` first.
private struct LoggedMemberWire: HTTPTransport {
    /// The member's rig wire.
    let wire: RigMemberWire
    /// The log.
    let log: MemberRequests

    /// Records `request`, then hands it to the rig's wire; a `/sync`'s completion is recorded as it passes.
    func start(_ request: TransportRequest, observer: any TransportObserver) -> any TransportHandle {
        guard log.record(request, of: wire.member) else {
            return wire.start(request, observer: observer)
        }
        return wire.start(request, observer: SyncEndObserver(observer: observer, log: log, member: wire.member))
    }

    /// Nothing is pooled.
    func flushConnections() async {}
}

/// An observer that records a `/sync`'s completion in the log, then passes every event on.
private final class SyncEndObserver: TransportObserver {
    /// The coordinator's observer.
    let observer: any TransportObserver
    /// The log.
    let log: MemberRequests
    /// The member whose request it is.
    let member: String

    /// Passes `observer` its events, recording the completion for `member` in `log`.
    init(observer: any TransportObserver, log: MemberRequests, member: String) {
        self.observer = observer
        self.log = log
        self.member = member
    }

    func transportReceivedHead() {
        observer.transportReceivedHead()
    }

    func transportReceived(byteCount: Int) {
        observer.transportReceived(byteCount: byteCount)
    }

    func transportSent(totalBytes: Int64) {
        observer.transportSent(totalBytes: totalBytes)
    }

    /// Records the end first, so a request the completion starts counts against an ended one.
    func transportFinished(_ completion: TransportCompletion) {
        log.syncEnded(of: member)
        observer.transportFinished(completion)
    }
}
