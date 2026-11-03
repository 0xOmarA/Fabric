import FabricNet
import FabricTestDoubles
import FabricTestServer
import Foundation
import Synchronization

/// The one transport every member of a `HostRig` sends through: `MemoryTransport` to the rig's `MemoryHomeserver`,
/// counting every request by the host its URL names. No member is ever composed with the system's URL loading, so a rig
/// opens no socket; a request for any other host fails as a name that does not resolve and is counted as unrouted,
/// which a test can assert is zero.
///
/// ```swift
/// let wire = RigWire(servers: ["hs.fabric.test": server])
/// let member = try await HostMember.start(options, platform: platform, output: output, wire: { _ in wire })
/// #expect(wire.counts.unrouted == 0)
/// ```
final class RigWire: HTTPTransport {
    /// The in-process wire.
    private let memory: MemoryTransport
    /// The hosts the rig serves.
    private let hosts: Set<String>
    /// The counts.
    private let state = Mutex(RigWireCounts())

    /// A wire to `servers`, keyed by the host of the URLs that reach each.
    init(servers: [String: MemoryHomeserver]) {
        memory = MemoryTransport(servers: servers)
        hosts = Set(servers.keys)
    }

    /// Counts `request` and hands it to the in-process wire.
    func start(_ request: TransportRequest, observer: any TransportObserver) -> any TransportHandle {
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

    /// Nothing is pooled.
    func flushConnections() async {}

    /// The requests so far.
    var counts: RigWireCounts {
        state.withLock { $0 }
    }
}

/// The requests a rig's members sent.
struct RigWireCounts: Sendable, Equatable {
    /// Requests for the rig's homeserver.
    var routed = 0
    /// Requests for any other host, which failed without leaving the process.
    var unrouted = 0
}
