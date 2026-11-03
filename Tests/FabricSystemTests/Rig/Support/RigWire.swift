import FabricNet
import FabricTestDoubles
import FabricTestServer
import Foundation
import Synchronization

/// The one wire every member of a `HostRig` sends through: `MemoryTransport` to the rig's `MemoryHomeserver`, counting
/// every request by the host its URL names. No member is ever composed with the system's URL loading, so a rig opens no
/// socket; a request for any other host fails as a name that does not resolve and is counted as unrouted, which a test
/// can assert is zero. Each member reaches it through a `RigMemberWire` of its own, so the rig's self-check
/// (`RigTime.checkRequest(_:from:)`) sees every request, and which member sent it, before it leaves.
///
/// ```swift
/// let wire = RigWire(servers: ["hs.fabric.test": server], timeline: time)
/// let member = try await HostMember.start(options, platform: platform, output: output, wire: { _ in RigMemberWire(wire: wire, member: "app-1") })
/// #expect(wire.counts.unrouted == 0)
/// ```
final class RigWire: Sendable {
    /// The in-process wire.
    private let memory: MemoryTransport
    /// The hosts the rig serves.
    private let hosts: Set<String>
    /// The rig's time, whose self-check sees every request first.
    private let timeline: RigTime
    /// The counts.
    private let state = Mutex(RigWireCounts())

    /// A wire to `servers`, keyed by the host of the URLs that reach each, checked by `timeline`.
    init(servers: [String: MemoryHomeserver], timeline: RigTime) {
        memory = MemoryTransport(servers: servers)
        hosts = Set(servers.keys)
        self.timeline = timeline
    }

    /// Checks and counts `request`, which `member` sent, and hands it to the in-process wire.
    func start(_ request: TransportRequest, observer: any TransportObserver, from member: String) -> any TransportHandle {
        timeline.checkRequest(request, from: member)
        let routed = request.url.host(percentEncoded: false).map { hosts.contains($0) } ?? false
        state.withLock { counts in
            if routed {
                counts.routed += 1
            } else {
                counts.unrouted += 1
            }
        }
        return memory.start(request, observer: observer)
    }

    /// The requests so far.
    var counts: RigWireCounts {
        state.withLock { $0 }
    }
}

/// One member's transport (`HostMember.start(wire:)`): the rig's wire, with the member's name on every request.
struct RigMemberWire: HTTPTransport {
    /// The rig's wire.
    let wire: RigWire
    /// The member's name.
    let member: String

    /// Hands `request` to the rig's wire as the member's.
    func start(_ request: TransportRequest, observer: any TransportObserver) -> any TransportHandle {
        wire.start(request, observer: observer, from: member)
    }

    /// Nothing is pooled.
    func flushConnections() async {}
}

/// The requests a rig's members sent.
struct RigWireCounts: Sendable, Equatable {
    /// Requests for the rig's homeserver.
    var routed = 0
    /// Requests for any other host, which failed without leaving the process.
    var unrouted = 0
}
