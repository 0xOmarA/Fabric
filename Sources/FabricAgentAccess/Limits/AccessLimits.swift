internal import FabricRuntime

/// The bounds of agent access 12.2, in one table: each is a constant here (or names the one constant its owner
/// declares, so two definitions cannot drift), each has a unit test at its edge (AA-T12), and none grows with time.
package enum AccessLimits {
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
