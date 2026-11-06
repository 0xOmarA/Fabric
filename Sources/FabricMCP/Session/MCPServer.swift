import FabricCore
import FabricMCPRelay

/// The accept loop (agent access 2.1): one `ConnectionServer` per connection, at most `connections` at once; a
/// connection past the bound is closed with `tooManyConnections`. The connections run as children of a tracked
/// discarding group in the caller's activity (backbone 3.7), so a tracked caller sees them reach their waits and an
/// ended connection leaves nothing behind in the group.
package struct MCPServer: Sendable {
    /// Where connections come from.
    private let listener: any MCPListener
    /// What serves them.
    private let handler: any MCPHandler
    /// The protocol bounds.
    private let limits: MCPLimits
    /// Most connections served at once.
    private let connections: Int
    /// Where each served connection's file transfers are listed (7.7).
    private let transfers: BridgeTransferDirectory
    /// Decides per measured peer whether it is served.
    private let admit: @Sendable (PeerContext) async -> ConnectionAdmission
    /// Hears once that a connection `admit` served has ended.
    private let release: @Sendable (PeerContext) async -> Void

    /// A server over a listener and a handler, listing each served connection's file transfers in `transfers`;
    /// `admit` decides per measured peer (agent access's `ConnectionBounds` counts its per-client and unapproved
    /// bounds there) and `release` gives a served connection's slot back when it ends.
    package init(
        listener: any MCPListener, handler: any MCPHandler, limits: MCPLimits = .standard, connections: Int = 32,
        transfers: BridgeTransferDirectory = BridgeTransferDirectory(),
        admit: @escaping @Sendable (PeerContext) async -> ConnectionAdmission = { _ in .serve },
        release: @escaping @Sendable (PeerContext) async -> Void = { _ in }
    ) {
        self.listener = listener
        self.handler = handler
        self.limits = limits
        self.connections = connections
        self.transfers = transfers
        self.release = release
        self.admit = admit
    }

    /// Serves until the listener stops; every connection ends with the calling task.
    package func run() async {
        let count = OpenConnections()
        await withTrackedDiscardingTaskGroup(in: Activity.current) { group in
            var number = 0
            for await connection in listener.connections() {
                guard await count.open(below: connections) else {
                    group.addTask("mcp.refuse") { await connection.close(.tooManyConnections) }
                    continue
                }
                number += 1
                let server = ConnectionServer(
                    connection: connection, handler: handler, limits: limits, number: number, transfers: transfers, admit: admit, release: release)
                group.addTask("mcp.connection") {
                    await server.run()
                    await count.closed()
                }
            }
            group.cancelAll()
        }
    }
}

/// The number of connections being served.
private actor OpenConnections {
    /// Connections open now.
    private var count = 0

    /// Counts one more connection when fewer than `bound` are open.
    func open(below bound: Int) -> Bool {
        guard count < bound else {
            return false
        }
        count += 1
        return true
    }

    /// One connection ended.
    func closed() {
        count -= 1
    }
}
