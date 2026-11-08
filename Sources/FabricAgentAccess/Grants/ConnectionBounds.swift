package import FabricCore
package import FabricMCP

/// The connection bounds of agent access 12.2 that need the client's standing: at most 8 connections per client and at
/// most 4 not approved in total (the 32 in total are `MCPServer`'s own bound). Approved clients' connections never
/// count against the unapproved 4, so processes nobody approved cannot crowd out approved clients; a connection past
/// either bound is closed with `tooManyConnections`.
///
/// A connection is counted with the standing it had when it opened and keeps that slot until it ends: a client approved
/// while connected holds an unapproved slot until it reconnects, which keeps both counts exact without re-reading the
/// grants at every change. The composition chains it after the transport's own admission (W12.7e):
///
/// ```swift
/// let bounds = ConnectionBounds(grants: directory)
/// let server = MCPServer(
///     listener: listener, handler: access, admit: { await bounds.admit($0) }, release: { await bounds.release($0) })
/// ```
package actor ConnectionBounds {
    /// What one served connection holds.
    private struct Slot: Sendable {
        /// The client it is counted for, when the measurement named one.
        let client: ClientKey?
        /// Whether it holds one of the unapproved slots.
        let unapproved: Bool
    }

    /// Where standings come from.
    private let grants: any GrantDirectory
    /// The slot of every served connection, by its number in this process.
    private var slots: [Int: Slot] = [:]
    /// Connections per client.
    private var perClient: [ClientKey: Int] = [:]
    /// Connections whose client was not approved when they opened.
    private var unapproved = 0

    /// Bounds over the standings `grants` answers.
    package init(grants: any GrantDirectory) {
        self.grants = grants
    }

    /// Serves `peer` when its client has fewer than `AccessLimits.connectionsPerClient` connections and, when it is not
    /// approved, fewer than `AccessLimits.unapprovedConnections` unapproved ones are open; counts it when served.
    package func admit(_ peer: PeerContext) async -> ConnectionAdmission {
        let slot: Slot
        switch await grants.standing(of: peer.principal) {
        case .unidentifiable: slot = Slot(client: nil, unapproved: true)
        case .notApproved(let key), .denied(let key): slot = Slot(client: key, unapproved: true)
        case .approved(let client): slot = Slot(client: client.key, unapproved: false)
        }
        if let client = slot.client, perClient[client, default: 0] >= AccessLimits.connectionsPerClient {
            return .overConnectionBound
        }
        if slot.unapproved, unapproved >= AccessLimits.unapprovedConnections {
            return .overConnectionBound
        }
        if let client = slot.client {
            perClient[client, default: 0] += 1
        }
        if slot.unapproved {
            unapproved += 1
        }
        slots[peer.connection] = slot
        return .serve
    }

    /// Gives back the slot of the served connection `peer`; a connection this never served changes nothing.
    package func release(_ peer: PeerContext) {
        guard let slot = slots.removeValue(forKey: peer.connection) else {
            return
        }
        if let client = slot.client {
            let left = perClient[client, default: 1] - 1
            perClient[client] = left > 0 ? left : nil
        }
        if slot.unapproved {
            unapproved -= 1
        }
    }

    /// The connections counted now, for the bounds' tests.
    package var counted: ConnectionCounts {
        ConnectionCounts(served: slots.count, unapproved: unapproved, clients: perClient.count)
    }
}

/// What `ConnectionBounds` holds (12.2), for the bounds' tests: nothing is kept for a connection that ended.
package struct ConnectionCounts: Sendable, Hashable {
    /// Connections served.
    package let served: Int
    /// Of them, the ones counted as unapproved.
    package let unapproved: Int
    /// Clients with at least one connection.
    package let clients: Int

    /// Counts.
    package init(served: Int, unapproved: Int, clients: Int) {
        self.served = served
        self.unapproved = unapproved
        self.clients = clients
    }
}
