import FabricTestHarness

/// MCP client peers started before a scenario asks for one (agent access 17.2): starting the official SDK's Python
/// process (its imports and the schema validators) is the longest part of a client's first connection, and it depends
/// on nothing a scenario holds, so `depth` peers wait ready, each taken once and replaced by a new one starting in the
/// background. A taken peer is an ordinary `MCPClientPeer` that has never connected; its test connects, disconnects
/// and stops it as before. Peers still waiting when the process ends exit with it, as every peer does when its standard
/// input closes.
actor WarmMCPPeers {
    /// The peers of this test process.
    static let shared = WarmMCPPeers(depth: 4)

    /// How many peers wait ready.
    private let depth: Int
    /// The ready peers, oldest first.
    private var ready: [MCPClientPeer] = []
    /// How many are starting.
    private var starting = 0

    /// A pool that keeps `depth` peers ready.
    init(depth: Int) {
        self.depth = depth
    }

    /// A ready peer, or one started now when none is; either way the pool starts replacements up to its depth.
    func take() async throws -> MCPClientPeer {
        let peer: MCPClientPeer
        if ready.isEmpty {
            refill()
            peer = try await MCPClientPeer.start()
        } else {
            peer = ready.removeFirst()
            refill()
        }
        return peer
    }

    /// Starts peers until ready and starting ones reach the depth.
    private func refill() {
        while ready.count + starting < depth {
            starting += 1
            Task.detached { [self] in
                let peer = try? await MCPClientPeer.start()
                await self.arrived(peer)
            }
        }
    }

    /// A peer that finished starting, or `nil` for one that failed to (the next `take` starts its own).
    private func arrived(_ peer: MCPClientPeer?) {
        starting -= 1
        if let peer {
            ready.append(peer)
        }
    }
}
