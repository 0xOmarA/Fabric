package import FabricAccount
package import FabricCore
internal import FabricCrypto
package import FabricRuntime
package import FabricStore
internal import os

/// Where step 2 records an unapproved client's request (agent access 4.3, 4.4 step 2): the agent's `access_request` row,
/// MAC'd under every registered account's request key, and the request notice that carries the activation token. The
/// agent's composition backs it with `AgentStoreRequests` and posts `fab1.a.request` from it (W12.7e).
package protocol AccessRequestSink: Sendable {
    /// Records `fields`, measured by this process, as the client's request row; whether the row was written.
    func record(_ fields: AccessRequestFields, activationToken: [UInt8]) async -> Bool
    /// Marks the client's row the most recently seen; whether a row was there to mark.
    func touch(_ client: ClientKey) async -> Bool
}

/// What step 2 answers an unapproved call (agent access 4.4 step 2, 12.1).
package enum UnapprovedAnswer: Sendable, Hashable {
    /// The unapproved bucket (per connection or for every unapproved client) is empty.
    case rateLimited(retryAfter: Duration)
    /// `client_not_approved` with the request's code.
    case notApproved(RequestCode)
}

/// Step 2 for clients that are not approved (agent access 4.4 step 2, 12.1, 12.2): the unapproved rate bucket is taken
/// first, per connection (burst 5, 30 a minute) and for every unapproved client together (burst 20, 120 a minute), so
/// copying a binary to make many "clients" costs a bounded number of calls; then the request is recorded at most once
/// per 10 minutes per client on the injected clock and otherwise answered from memory with no write.
///
/// The refusals of clients with no grant (unapproved, and denied, which take no bucket) are counted here too, in memory,
/// and handed to the activity log at the client's first refusal and then at most once per 10 minutes, so a client
/// nobody approved cannot make the agent write at its call rate (4.4 step 2, 11); a refusal of the unapproved bucket
/// itself is neither counted nor written. A client's counts since its last write are written only with its next
/// refusal 10 or more minutes later, so the counts of a client that makes no later refusal (it stops calling or is
/// approved), and of a client dropped past the bound, are not written while the agent runs, and every count not yet
/// written is lost when the agent stops: each client loses at most the refusals of the 10 minutes after its last write.
///
/// Memory is bounded like the rows it mirrors: at most `AccessLimits.unapprovedClients` clients with a request and as
/// many with refusal counts, each map dropping the client whose request or counts were least recently written first,
/// and `AccessLimits.unapprovedBuckets` connection buckets, dropping the bucket with the earliest refill instant first.
package actor UnapprovedCalls {
    /// The per-connection bucket.
    static let perConnection = BucketLimit(burst: 5, refill: 30, per: .minute)
    /// The bucket of every unapproved client together.
    static let together = BucketLimit(burst: 20, refill: 120, per: .minute)

    /// The clock.
    private let time: TimeSource
    /// Where requests are recorded.
    private let sink: any AccessRequestSink
    /// The shared bucket.
    private var shared: Bucket
    /// The per-connection buckets.
    private var connections: [Int: Bucket] = [:]
    /// What this process recorded per client.
    private var requests: [ClientKey: RecordedRequest] = [:]
    /// The refusals of clients with no grant not yet written, with when each client's were last written.
    private var refusals: [ClientKey: PendingRefusals] = [:]

    /// Step 2's unapproved half on `time`, recording into `sink`.
    package init(time: TimeSource, sink: any AccessRequestSink) {
        self.time = time
        self.sink = sink
        shared = Bucket(tokens: Self.together.burst, refilledAt: time.continuousNow)
    }

    /// The answer to one call of the unapproved client `client` on `connection`, which declared `declaredName`.
    package func admit(_ client: MeasuredClient, declaredName: String?, connection: Int) async -> UnapprovedAnswer {
        let now = time.continuousNow
        var connectionBucket = connections[connection] ?? Bucket(tokens: Self.perConnection.burst, refilledAt: now)
        connectionBucket.refill(Self.perConnection, now: now)
        shared.refill(Self.together, now: now)
        guard connectionBucket.tokens > 0 else {
            store(connectionBucket, for: connection)
            return .rateLimited(retryAfter: Self.perConnection.tokenInterval - connectionBucket.refilledAt.duration(to: now))
        }
        guard shared.tokens > 0 else {
            store(connectionBucket, for: connection)
            return .rateLimited(retryAfter: Self.together.tokenInterval - shared.refilledAt.duration(to: now))
        }
        connectionBucket.tokens -= 1
        shared.tokens -= 1
        store(connectionBucket, for: connection)
        let key = client.key
        if var known = requests[key] {
            if known.writtenAt.duration(to: now) >= AccessLimits.requestRefresh {
                known.writtenAt = now
                requests[key] = known
                if !(await sink.touch(key)), requests[key]?.code == known.code {
                    // No row was there to mark (the store lost or dropped it): the next call writes it again.
                    requests[key] = nil
                }
            }
            return .notApproved(known.code)
        }
        let code = RequestCode.random()
        var generator = SystemRandomNumberGenerator()
        let token = RandomBytes.bytes(count: 16, using: &generator)
        let fields = AccessRequestFields(
            identity: ClientIdentity(code: client.code, kind: client.kind, displayName: Self.displayName(of: client), iconPath: client.bundlePath),
            teamName: nil, declaredName: declaredName, code: code, activationHash: SHA256Digest.hash(token))
        remember(RecordedRequest(code: code, writtenAt: now), for: key)
        if !(await sink.record(fields, activationToken: token)), requests[key]?.code == code {
            // The row was not written (a busy or failing store): nothing remembers it, so the next call writes it.
            requests[key] = nil
        }
        return .notApproved(code)
    }

    /// Counts one refusal of `client`, which holds no grant, for `tool` with `code`, and answers what to write now: every
    /// count of the client not yet written when this is its first refusal or its last write is 10 minutes old on the
    /// injected clock, and nothing otherwise.
    package func refused(_ client: ClientKey, tool: ToolName, code: String) -> [RefusalCount] {
        let now = time.continuousNow
        let key = RefusalKey(tool: tool, code: code)
        guard var pending = refusals[client] else {
            if refusals.count >= AccessLimits.unapprovedClients, let oldest = refusals.min(by: { $0.value.writtenAt < $1.value.writtenAt }) {
                refusals[oldest.key] = nil
            }
            refusals[client] = PendingRefusals(writtenAt: now, counts: [:])
            return [RefusalCount(client: client, tool: tool, code: code, count: 1)]
        }
        pending.counts[key, default: 0] &+= 1
        guard pending.writtenAt.duration(to: now) >= AccessLimits.requestRefresh else {
            refusals[client] = pending
            return []
        }
        refusals[client] = PendingRefusals(writtenAt: now, counts: [:])
        return pending.counts.sorted { $0.key < $1.key }.map { entry in
            RefusalCount(client: client, tool: entry.key.tool, code: entry.key.code, count: entry.value)
        }
    }

    /// Forgets `client`'s request (approved, denied or removed), so its next unapproved call records a new one.
    package func forget(_ client: ClientKey) {
        requests[client] = nil
    }

    /// Forgets every client's request (Forget All Apps…), so each one's next unapproved call records a new one.
    package func forgetAll() {
        requests = [:]
    }

    /// How many clients and connections are remembered, for the bounds' tests.
    package var remembered: RememberedCounts {
        RememberedCounts(clients: requests.count, connections: connections.count, refusingClients: refusals.count)
    }

    /// The name 3.5 shows: the bundle's or the table's name, the signing identifier, or Fabric's own title for unsigned
    /// code (whose bundle name anyone can choose).
    static func displayName(of client: MeasuredClient) -> String {
        switch client.displayName {
        case .bundleName(let name), .listed(let name), .signingIdentifier(let name): name
        case .fabricTitle: "An unsigned program"
        }
    }

    /// Keeps `bucket` for `connection`, dropping the least recently used past the bound.
    private func store(_ bucket: Bucket, for connection: Int) {
        if connections[connection] == nil, connections.count >= AccessLimits.unapprovedBuckets,
            let oldest = connections.min(by: { $0.value.refilledAt < $1.value.refilledAt })
        {
            connections[oldest.key] = nil
        }
        connections[connection] = bucket
    }

    /// Remembers `request` for `client`, dropping the least recently written past the bound.
    private func remember(_ request: RecordedRequest, for client: ClientKey) {
        if requests.count >= AccessLimits.unapprovedClients, let oldest = requests.min(by: { $0.value.writtenAt < $1.value.writtenAt }) {
            requests[oldest.key] = nil
        }
        requests[client] = request
    }
}

/// What `UnapprovedCalls` remembers.
package struct RememberedCounts: Sendable, Hashable {
    /// Clients with a recorded request.
    package let clients: Int
    /// Connections with a bucket.
    package let connections: Int
    /// Clients with refusal counts.
    package let refusingClients: Int

    /// Counts.
    package init(clients: Int, connections: Int, refusingClients: Int) {
        self.clients = clients
        self.connections = connections
        self.refusingClients = refusingClients
    }
}

/// One client's refusals not yet written.
private struct PendingRefusals {
    /// When its counts were last written, on the injected clock.
    var writtenAt: ContinuousClock.Instant
    /// The counts by tool and code.
    var counts: [RefusalKey: Int64]
}

/// What a refusal is counted under: the tool and the code.
private struct RefusalKey: Hashable, Comparable {
    /// The tool.
    let tool: ToolName
    /// The code.
    let code: String

    /// By tool, then code, so a write lists its counts in one order.
    static func < (lhs: RefusalKey, rhs: RefusalKey) -> Bool {
        lhs.tool.rawValue != rhs.tool.rawValue ? lhs.tool.rawValue < rhs.tool.rawValue : lhs.code < rhs.code
    }
}

/// A request this process recorded.
private struct RecordedRequest {
    /// Its code.
    let code: RequestCode
    /// When its row was last written, on the injected clock.
    var writtenAt: ContinuousClock.Instant
}

/// One token bucket of whole tokens.
private struct Bucket {
    /// Whole tokens left.
    var tokens: Int64
    /// The instant the partial token accruing now started.
    var refilledAt: ContinuousClock.Instant

    /// Adds the whole tokens that accrued since `refilledAt`, up to the burst.
    mutating func refill(_ limit: BucketLimit, now: ContinuousClock.Instant) {
        guard tokens < limit.burst else {
            refilledAt = now
            return
        }
        let whole = Int64(refilledAt.duration(to: now) / limit.tokenInterval)
        guard whole > 0 else {
            return
        }
        if whole >= limit.burst - tokens {
            tokens = limit.burst
            refilledAt = now
        } else {
            tokens += whole
            refilledAt = refilledAt.advanced(by: limit.tokenInterval * Int(whole))
        }
    }
}

/// The production request sink's storage half (agent access 4.3): `access_request` rows in `agent.sqlite`, MAC'd under
/// the request keys of the accounts registered now, and the fields this process measured, kept in memory so an added
/// account signs only those (and rows that already verify, `AccessRequestReader.resigned`).
package actor AgentStoreRequests {
    /// The store.
    private let store: AgentStatusStore
    /// The registered accounts' keys.
    private let accounts: @Sendable () async -> [AccessKeyring]
    /// What this process measured, by client.
    private var measured: [ClientKey: AccessRequestFields] = [:]
    /// The clients of `measured`, least recently recorded or refreshed first (the store's `seen_order`, which a record
    /// and a refresh both move, and `UnapprovedCalls`' `writtenAt`), so the one dropped past the bound is the one whose
    /// row the store's own cap drops first.
    private var recordedOrder: [ClientKey] = []
    /// Whether a record, refresh or re-sign is using the request store.
    private var writing = false
    /// Mutations waiting for the current write, in arrival order.
    private var writeWaiters: [TrackedResumer<Void, Never>] = []

    /// Requests in `store`, signed under `accounts`' keys.
    package init(store: AgentStatusStore, accounts: @escaping @Sendable () async -> [AccessKeyring]) {
        self.store = store
        self.accounts = accounts
    }

    /// Writes `fields` with one MAC per registered account; whether the row was written (a failure is logged and the
    /// call still answers). At most `AccessLimits.accessRequests` clients' fields are kept, the least recently recorded
    /// or refreshed dropped first.
    @discardableResult
    package func record(_ fields: AccessRequestFields) async -> Bool {
        await beginWrite()
        defer { endWrite() }
        let key = fields.identity.key
        recordedOrder.removeAll { $0 == key }
        if measured[key] == nil, measured.count >= AccessLimits.accessRequests, !recordedOrder.isEmpty {
            measured[recordedOrder.removeFirst()] = nil
        }
        recordedOrder.append(key)
        measured[key] = fields
        do {
            try await store.recordAccessRequest(fields, macs: fields.macs(under: await accounts()))
            return true
        } catch {
            Log.agentAccess.error("an agent-access request row could not be written: \(cases: error)")
            return false
        }
    }

    /// How many clients' measured fields are kept, for the bound's test.
    package var measuredCount: Int {
        measured.count
    }

    /// Marks `client`'s row the most recently seen, and its measured fields the most recently recorded, so the client
    /// dropped past the bound is the one whose row the store drops. Returns whether a row was there to mark.
    @discardableResult
    package func touch(_ client: ClientKey) async -> Bool {
        await beginWrite()
        defer { endWrite() }
        if measured[client] != nil {
            recordedOrder.removeAll { $0 == client }
            recordedOrder.append(client)
        }
        do {
            return try await store.touchAccessRequest(client)
        } catch {
            Log.agentAccess.error("an agent-access request row could not be refreshed: \(cases: error)")
            return false
        }
    }

    /// An account was added (4.3): every row is signed anew for the accounts registered now when this process measured
    /// it or it verifies under `previous`, and deleted otherwise, in one transaction. The keys are loaded before
    /// reading the rows so a request can be recorded while the keys load, then be included in the rewrite.
    package func accountsChanged(previous: [AccessKeyring]) async throws(StoreFailure) {
        let current = await accounts()
        await beginWrite()
        defer { endWrite() }
        let rows = try await store.accessRequests()
        let kept = AccessRequestReader.resigned(rows, measured: measured, previous: previous, accounts: current)
        try await store.replaceAccessRequests(with: kept)
    }

    /// Waits for exclusive access across the store's suspending reads and writes.
    private func beginWrite() async {
        guard writing else {
            writing = true
            return
        }
        await TrackedContinuation.wait { (resumer: TrackedResumer<Void, Never>) in writeWaiters.append(resumer) }
    }

    /// Hands the write to the next mutation, or makes the store available.
    private func endWrite() {
        guard !writeWaiters.isEmpty else {
            writing = false
            return
        }
        writeWaiters.removeFirst().resume(returning: ())
    }
}
