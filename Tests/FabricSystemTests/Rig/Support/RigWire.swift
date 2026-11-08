import FabricCore
import FabricNet
import FabricTestDoubles
import FabricTestServer
import Foundation
import Synchronization

/// The one wire every member of a `HostRig` sends through: `MemoryTransport` to the rig's `MemoryHomeserver`, counting
/// every request by the host its URL names. No member is ever composed with the system's URL loading, so a rig opens no
/// socket; a request for any other host fails as a name that does not resolve and is counted as unrouted, which a test
/// can assert is zero. Each member reaches it through a `RigMemberWire` of its own, so the rig's self-check
/// (`RigTime.checkRequest(_:from:)`) sees every request, and which member sent it, before it leaves; the member's wire
/// collects every answer as URL loading does, counted in the member's census (`MemoryCollection.urlLoading`, CR-W13-133),
/// so a `/sync` body above the spill threshold spills to the account's file and `files.open` and `net.responseBody`
/// move as they do in the shipped process.
///
/// It also knows, per member, how many of the member's requests the server holds unanswered (`heldByServer(of:)`,
/// the member's `MemoryTransport.heldByServers`): the world's side of the rig's rest rule, which compares it with the
/// exchanges the member's coordinator has on the wire (`RigHost.exchanges`, CR-W13-168).
///
/// ```swift
/// let wire = RigWire(servers: ["hs.fabric.test": server], timeline: time)
/// let member = try await HostMember.start(
///     options, platform: platform, output: output, wire: { RigMemberWire(wire: wire, member: "app-1", census: $0) })
/// #expect(wire.counts.unrouted == 0)
/// #expect(wire.heldByServer(of: "app-1") == 1)   // the member's parked long poll
/// ```
final class RigWire: Sendable {
    /// The servers by host name.
    let servers: [String: MemoryHomeserver]
    /// The hosts the rig serves.
    private let hosts: Set<String>
    /// The rig's time, whose self-check sees every request first.
    private let timeline: RigTime
    /// The counts.
    private let state = Mutex(RigWireCounts())
    /// Each member's in-process wire to the servers, by member name.
    private let memberWires = Mutex<[String: MemoryTransport]>([:])

    /// A wire to `servers`, keyed by the host of the URLs that reach each, checked by `timeline`.
    init(servers: [String: MemoryHomeserver], timeline: RigTime) {
        self.servers = servers
        hosts = Set(servers.keys)
        self.timeline = timeline
    }

    /// Checks and counts `request`, which `member` sent, and hands it to the member's in-process wire `memory`.
    func start(
        _ request: TransportRequest, observer: any TransportObserver, from member: String, through memory: MemoryTransport
    ) -> any TransportHandle {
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

    /// Records `memory` as the in-process wire of `member`, whose requests it hands to the servers.
    fileprivate func register(_ memory: MemoryTransport, of member: String) {
        memberWires.withLock { $0[member] = memory }
    }

    /// How many of `member`'s requests the servers hold unanswered now: received and not yet answered back. 0 for a
    /// name no member's wire registered.
    func heldByServer(of member: String) -> Int {
        memberWires.withLock { $0[member] }?.heldByServers ?? 0
    }
}

/// One member's transport (`HostMember.start(wire:)`): the rig's wire, with the member's name on every request, over an
/// in-process wire of its own that collects answers as URL loading does in the member's census.
struct RigMemberWire: HTTPTransport {
    /// The rig's wire.
    let wire: RigWire
    /// The member's name.
    let member: String
    /// The member's in-process wire to the rig's servers.
    private let memory: MemoryTransport

    /// The wire of `member`, whose composition counts in `census`; the rig's wire reads its servers' held count.
    init(wire: RigWire, member: String, census: ResourceCensus) {
        self.wire = wire
        self.member = member
        memory = MemoryTransport(servers: wire.servers, collection: .urlLoading(AnswerCollection(census: census)))
        wire.register(memory, of: member)
    }

    /// Hands `request` to the rig's wire as the member's.
    func start(_ request: TransportRequest, observer: any TransportObserver) -> any TransportHandle {
        wire.start(request, observer: observer, from: member, through: memory)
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
