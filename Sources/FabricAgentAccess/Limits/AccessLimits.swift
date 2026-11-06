internal import FabricMCP
internal import FabricRuntime

/// The bounds of agent access 12.2, in one table: each is a constant here (or names the one constant its owner
/// declares, so two definitions cannot drift), each has a unit test at its edge (AA-T12), and none grows with time.
/// The bridge's bounds live in FabricMCPRelay, which agent access does not link: their rows here are the documented
/// values, and AA-T12 compares them with `RelayLimits.standard`.
package enum AccessLimits {
    /// The largest inbound line (client to Fabric): a 3 MiB base64 file with 1 MiB of other members fits.
    package static let inboundLine = MCPLimits.standard.inboundLineBytes
    /// The largest outbound line (Fabric to client): a 4 MiB blob as base64 with its envelope fits.
    package static let outboundLine = MCPLimits.standard.outboundLineBytes
    /// The deepest JSON nesting.
    package static let jsonNesting = MCPLimits.standard.nesting
    /// The bytes waiting behind the line being written before a connection that stopped reading is closed; the
    /// transport enforces it.
    package static let outboundQueue = MCPLimits.outboundQueueBytes
    /// Lines retained per connection for replay (3.3).
    package static let retainedLines = MCPLimits.standard.retainedLines
    /// Bytes of lines retained per connection.
    package static let retainedBytes = MCPLimits.standard.retainedBytes
    /// Bytes of forwarded lines the bridge keeps until acknowledged (3.3), `RelayLimits.standard.unacknowledgedBytes`.
    package static let bridgeUnacknowledged = 256 * 1_024
    /// File transfers per connection (7.7).
    package static let fileTransfersPerConnection = FileTransferSlots.perConnection
    /// File transfers per process.
    package static let fileTransfersPerProcess = FileTransferSlots.perProcess
    /// Bytes of one file read from this Mac (or less when the server's `m.upload.size` is smaller).
    package static let fileTransferBytes = FileIntakeStep.maximumBytes
    /// Requests in flight per connection, waits not counted.
    package static let inFlightPerConnection = AccessServer.maximumInFlightPerConnection
    /// Requests in flight per process.
    package static let inFlightPerProcess = AccessServer.maximumInFlight
    /// Pending waits per connection.
    package static let waitsPerConnection = 4
    /// Pending waits per client.
    package static let waitsPerClient = 8
    /// Pending waits per process.
    package static let waitsPerProcess = 32
    /// Connections in total.
    package static let connections = 32
    /// Connections per client.
    package static let connectionsPerClient = 8
    /// Unapproved connections in total.
    package static let unapprovedConnections = 4
    /// Per-connection unapproved rate buckets kept in memory: one per unapproved connection that can be open at once,
    /// the least recently used dropped past it (a closed connection's bucket is the one dropped).
    package static let unapprovedBuckets = unapprovedConnections
    /// Unapproved clients whose request this process remembers: one per request row it can hold.
    package static let unapprovedClients = accessRequests
    /// Subscribed URIs honoured per listen stream (counted in that request alone).
    package static let subscriptionsPerStream = 32
    /// Listen streams per connection.
    package static let listenStreamsPerConnection = 4
    /// Legacy subscriptions per legacy session.
    package static let legacySubscriptions = 32
    /// Used confirmation tokens kept (4.7).
    package static let usedConfirmations = ConfirmationLedger.capacity
    /// Access request rows (`access_request`).
    package static let accessRequests = AgentStatusStore.maximumAccessRequests
    /// Account-less activity rows.
    package static let accountlessActivity = AgentStatusStore.maximumAccountlessActivity
    /// Activity rows per account.
    package static let activityPerAccount = AgentStatusStore.maximumActivityPerAccount
    /// Clients with rate buckets.
    package static let rateLimitedClients = AccessRateLimiter.maximumClients
    /// Arrivals per journal read.
    package static let journalRead = 200
    /// Bytes of one media read.
    package static let mediaRead = 4 * 1_024 * 1_024
    /// Characters of one result.
    package static let resultCharacters = ResultBudget.maximumCharacters
    /// How long a request row's last-seen is left unrefreshed (4.4 step 2).
    package static let requestRefresh = Duration.seconds(600)
}
