internal import FabricRuntime

package enum AccessLimits {
    package static let resultCharacters = 48_000
    /// Pending waits per connection.
    package static let waitsPerConnection = 4
    /// Pending waits per client.
    package static let waitsPerClient = 8
    /// Pending waits per process.
    package static let waitsPerProcess = 32
    package static let connectionsPerClient = 8
    /// Unapproved connections in total.
    package static let unapprovedConnections = 4
    /// Per-connection unapproved rate buckets kept in memory: one per unapproved connection that can be open at once,
    /// the least recently used dropped past it (a closed connection's bucket is the one dropped).
    package static let unapprovedBuckets = unapprovedConnections
    /// Unapproved clients whose request this process remembers: one per request row it can hold.
    package static let unapprovedClients = accessRequests
    /// Access request rows (`access_request`).
    package static let accessRequests = AgentStatusStore.maximumAccessRequests
    /// Arrivals per journal read.
    package static let journalRead = 200
    /// Bytes of one media read.
    package static let mediaRead = 4 * 1_024 * 1_024
    /// How long a request row's last-seen is left unrefreshed (4.4 step 2).
    package static let requestRefresh = Duration.seconds(600)
}
