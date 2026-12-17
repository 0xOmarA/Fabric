package import FabricCore
package import FabricMCP
internal import FabricRuntime
package import FabricSearch
package import FabricSync
package import FabricStore
internal import FabricWork
internal import os

/// Reads and event notifications under the grants admitted for this call.
package struct QueryContext: Sendable {
    package let accounts: [AccountReads]
    package let progress: CallProgress
    package let events: EventReads
    package let offers: ToolOffers
    package let clock: QueryClock
    package let media: MediaHandleClock
    private let client: ClientKey
    private let resolved: AccountReads?
    private let gatedRooms: [FieldName: GatedRoom]
    private let gateway: CommandGateway
    private let assertion: CallAssertion

    init(_ invocation: ToolInvocation, accounts: CallAccounts, rooms: [FieldName: GatedRoom]) {
        let services = invocation.services
        gateway = services.gateway
        client = invocation.client.key
        assertion = invocation.assertion
        resolved = accounts.resolved.map { AccountReads(grant: $0, source: services.gateway.reads) }
        self.accounts = accounts.grants.map { AccountReads(grant: $0, source: services.gateway.reads) }
        gatedRooms = rooms
        progress = CallProgress(reporter: invocation.progress)
        events = EventReads(
            hub: services.events, client: client, connection: invocation.connection, accounts: accounts.grants,
            reapproval: invocation.reapproval)
        offers = services.offers
        clock = QueryClock(time: services.gateway.time)
        media = services.media
    }

    package func tokens() async throws(ToolError) -> AccessTokens {
        let key = try account().grant.account
        return AccessTokens(client: client, account: key, keys: try await gateway.keys.keys(for: key))
    }

    func chargeForServerRead() async throws(ToolError) {
        let key = try account().grant.account
        if case .refused(let delay) = await gateway.limiter.take(.homeserverRead, for: client) {
            throw .rateLimited(retryAfter: delay)
        }
        if case .refused(let delay) = await gateway.quotas.charge([.homeserverRead], client: client, account: key) {
            throw .rateLimited(retryAfter: delay)
        }
    }

    /// A read can request only a local fill of stored history. Only the owning process paginates.
    func fillHistory(
        _ gaps: [GapID], in room: VisibleRoom, limit: HistoryFillLimit, input: ReadMessages.Input, wait: Duration
    ) async throws(ToolError) -> Bool {
        try await gateway.fillHistory(
            gaps, in: room, limit: limit, under: account().grant, client: client,
            digest: CommandIdentity.digest(of: ReadMessages.Input.shape.encode(input)),
            wait: wait, progress: progress, outside: assertion)
    }

    /// The account the framework resolved from the input's account field, or the only granted account; a tool with no
    /// account field and several accounts asking for one is an `internal_fault`, since it should read `accounts`.
    package func account() throws(ToolError) -> AccountReads {
        guard let resolved else {
            throw .internalFault(FaultReference.logged("a body asked for the account of a call that resolved none"))
        }
        return resolved
    }

    /// The authenticated idempotent reads of the resolved account that touch neither store nor crypto (6.2): the
    /// directory, people search, profiles, alias resolution and room summaries, each through the newest episode's
    /// request sender under its own deadline. A call that resolved no account has none (`internal_fault`).
    package func directory() async throws(ToolError) -> DirectoryReads {
        try await account().directory()
    }

    /// The conversation a room gate names, exactly as dispatch resolved and checked it, with the capabilities it read.
    /// A body uses this for a gated argument, never a second resolution, so it cannot act on another room than the
    /// gate checked; asking for an argument no room gate named is an `internal_fault`.
    package func gatedRoom<Input: ToolInput>(_ argument: any KeyPath<Input, ConversationRef> & Sendable) throws(ToolError) -> GatedRoom {
        guard let name = Input.shape.fieldName(reading: argument), let room = gatedRooms[name] else {
            throw .internalFault(FaultReference.logged("a body asked for a room no room gate resolved"))
        }
        return room
    }
}

/// One granted account as a body reads it (agent access 6.0, 4.10): any engine read model by type, built over the
/// account's readers with the grant's room filter, and the grant's one room resolver, whose `VisibleRoom` is the only key
/// a room-scoped model is built from. A body never sees a `DatabaseReader` or SQL.
///
/// The models are built on demand and `async`, since the account's readers are opened through `ProcessAccess` whoever
/// owns the account (6.1), and a store that cannot be read answers `account_unavailable` (CR-W12-109).
package struct AccountReads: Sendable, Hashable {
    /// The grant the reads go through.
    package let grant: AccessGrant
    /// Where the readers and the resolver come from.
    private let source: any AccountReadSource

    /// Reads under `grant` from `source`.
    init(grant: AccessGrant, source: any AccountReadSource) {
        self.grant = grant
        self.source = source
    }

    /// The account's own user ID.
    package var user: UserId { grant.user }

    /// Any account-wide engine read model by type (`ConversationListing`): the grant's predicate is applied inside its
    /// query (4.10).
    package func read<Model: AgentReadable>(_ type: Model.Type) async throws(ToolError) -> Model {
        Model(scope: try await source.scope(under: grant))
    }

    /// Any room-scoped engine read model by type, for a room the resolver returned.
    package func room<Model: AgentRoomReadable>(_ type: Model.Type, in room: VisibleRoom) async throws(ToolError) -> Model {
        Model(scope: try await source.scope(under: grant), room: room)
    }

    /// The grant's one room resolver (4.10): a room the grant hides, or one in none of `memberships`, answers
    /// `conversation_not_found` exactly like an unknown one.
    package func visibleRoom(_ reference: ConversationRef, in memberships: Set<OwnMembership>) async throws(ToolError) -> VisibleRoom {
        try await source.visibleRoom(reference, in: memberships, under: grant)
    }

    /// The homeserver reads of the account (6.2): the directory, people search, profiles, aliases and room summaries,
    /// through the newest episode's request sender whoever owns the account.
    package func directory() async throws(ToolError) -> DirectoryReads {
        try await source.directory(under: grant)
    }

    /// The account's standing now (15.1): its kind, device, state and capabilities; never fails, since an account
    /// whose store cannot be read is listed as `unavailable`; `nil` for an account that is never listed (being created,
    /// retired or logging out, or no longer registered).
    package func standing() async -> AccountStanding? {
        await source.standing(under: grant)
    }

    /// The room of `event` through the grant's resolver (4.10): `event_not_found` for an event the store does not hold
    /// or one of a room the grant hides, so a reply or thread target is checked against its conversation.
    package func visibleRoom(ofEvent event: EventId) async throws(ToolError) -> VisibleRoom {
        try await source.visibleRoom(ofEvent: event, under: grant)
    }

    /// `person`'s profile as the servers answer `GET /profile` (6.2): found with the display name, `notFound` only for
    /// `M_NOT_FOUND`, and `failed` or `cancelled` when no server answered, which says nothing about the person.
    package func profile(of person: UserId) async throws(ToolError) -> ProfileLookup {
        try await source.profile(of: person, under: grant)
    }

    /// The media handle `handle` opened with `tokens`, and the room of its event resolved again under the grant now
    /// (4.6, 4.8): a handle does not seal the room, so one issued before its room was hidden (encryption turned on,
    /// "Include encrypted conversations" turned off) answers `event_not_found`, like an event the store does not hold.
    package func media(_ handle: String, tokens: AccessTokens) async throws(ToolError) -> ResolvedMedia {
        let reference = try MediaHandle.open(handle, tokens: tokens)
        return ResolvedMedia(reference: reference, room: try await source.visibleRoom(ofEvent: reference.event, under: grant))
    }

    /// Two reads are the same when their grants are.
    package static func == (lhs: AccountReads, rhs: AccountReads) -> Bool {
        lhs.grant == rhs.grant
    }

    /// Hashes the grant.
    package func hash(into hasher: inout Hasher) {
        hasher.combine(grant)
    }
}

/// Keep a long wait alive while a client is listening for progress.
package struct QueryClock: Sendable {
    private let clock: any Clock<Duration>
    /// The tracked activity the call's tasks belong to, so a test host's settle sees a body's own children.
    private let activity: Activity

    /// The clock of a call on `time`'s continuous clock and activity; only the dispatcher builds one.
    init(time: TimeSource) {
        clock = time.continuous
        activity = time.activity
    }

    /// Runs `body` and, while it is pending, calls `tick` with 1, 2, … once every `interval` of the clock whose instant
    /// lies before `end`; the ticks stop when `body` answers, and a cancelled call ends both. The two run as tracked
    /// children `<label>.body` and `<label>.keepalive` of the call's activity, so a test host's settle sees them parked,
    /// and the ticks' sleeps leave the call's assertion to `body` (a wait lets it go itself).
    package func keepingAlive<Value: Sendable>(
        _ label: String, every interval: Duration, before end: Duration, tick: @escaping @Sendable (Int64) async -> Void,
        _ body: @escaping @Sendable () async throws(ToolError) -> Value
    ) async throws(ToolError) -> Value {
        let clock = clock
        let outcome = await withTrackedTaskGroup(in: activity, of: KeptAlive<Value>.self) { group -> Result<Value, ToolError>? in
            group.addTask("\(label).keepalive") {
                var sent: Int64 = 0
                while interval * Int(sent + 1) < end {
                    do {
                        try await clock.sleep(for: interval)
                    } catch {
                        break
                    }
                    sent += 1
                    await tick(sent)
                }
                return .keptAlive
            }
            group.addTask("\(label).body") {
                do throws(ToolError) {
                    return .answered(.success(try await body()))
                } catch {
                    return .answered(.failure(error))
                }
            }
            while let next = await group.next() {
                if case .answered(let answer) = next {
                    group.cancelAll()
                    return answer
                }
            }
            return nil
        }
        guard let outcome else {
            throw .internalFault(FaultReference.logged("a kept-alive call ended without an answer"))
        }
        return try outcome.get()
    }
}

/// What one child of `QueryClock.keepingAlive` ended with.
private enum KeptAlive<Value: Sendable>: Sendable {
    /// The ticks ended: the last instant before the end passed, or the call was cancelled.
    case keptAlive
    /// The body answered.
    case answered(Result<Value, ToolError>)
}

/// Where `AccountReads` reads (agent access 6.0, 6.1, 4.10): the agent's composition backs it with
/// `ProcessAccountSources` over `ProcessAccess`; the framework tests with doubles.
package protocol AccountReadSource: Sendable {
    /// The scope of `grant`'s account: its readers and the grant's room filter.
    func scope(under grant: AccessGrant) async throws(ToolError) -> AccountReadScope
    /// The room `reference` names when `grant` shows it and the account's membership is one of `memberships`.
    func visibleRoom(_ reference: ConversationRef, in memberships: Set<OwnMembership>, under grant: AccessGrant) async throws(ToolError) -> VisibleRoom
    /// The room of `event` when the store holds the event and `grant` shows its room; `event_not_found` otherwise.
    func visibleRoom(ofEvent event: EventId, under grant: AccessGrant) async throws(ToolError) -> VisibleRoom
    /// The homeserver reads of `grant`'s account (6.2).
    func directory(under grant: AccessGrant) async throws(ToolError) -> DirectoryReads
    /// `grant`'s account's standing now (15.1).
    func standing(under grant: AccessGrant) async -> AccountStanding?
    /// `person`'s profile, as `grant`'s homeserver answers.
    func profile(of person: UserId, under grant: AccessGrant) async throws(ToolError) -> ProfileLookup
    /// Whether a homeserver read of `grant`'s account that has not answered yet waits for an owner (2.4, 6.2): no
    /// episode's sender yet, or a rejected token whose refresh the owner has not made.
    func awaitsOwner(under grant: AccessGrant) async -> Bool
}

/// A media handle a read opened (agent access 4.8): what it seals and its event's room as the grant shows it now.
package struct ResolvedMedia: Sendable, Hashable {
    /// The event, file and encryption info the handle sealed.
    package let reference: MediaReference
    /// The event's room, resolved at this read.
    package let room: VisibleRoom
}

/// A conversation a room gate resolved through the grant's resolver (4.10) and checked, with the capabilities read
/// once for the check.
package struct GatedRoom: Sendable, Equatable {
    package let room: RoomId
    /// What the account may do there.
    package let capabilities: RoomCapabilities

    package init(room: RoomId, capabilities: RoomCapabilities) {
        self.room = room
        self.capabilities = capabilities
    }
}

/// A call's progress reporter: the protocol layer's when the request asked for progress, otherwise nothing.
package struct CallProgress: Sendable {
    /// The protocol layer's reporter, when the request asked for progress.
    private let reporter: ProgressReporter?

    /// Progress through `reporter`.
    init(reporter: ProgressReporter?) {
        self.reporter = reporter
    }

    /// Whether the client asked for progress (its request carried a progress token).
    package var isRequested: Bool {
        reporter != nil
    }

    /// Reports progress with Fabric's own message, when the client asked for progress.
    package func report(progress: Int64, total: Int64?, message: StaticString?) async {
        await reporter?.report(progress: progress, total: total, message: message?.description)
    }
}

/// The event hub as a body reads it (agent access 5.4, 8.5): one wait over every granted account the call covers, for
/// this client and the connection the call came on, so the hub's per-connection and per-client bounds and its narrowing
/// apply to it. The tool resolves the kinds and the applied timeout; the hub reads the journals, derives and gathers.
///
/// ```swift
/// let result = try await context.events.wait(kinds: ["message"], includeMyOwn: false, after: input.after, timeout: .seconds(30))
/// ```
package struct EventReads: Sendable {
    private let hub: EventHub
    private let client: ClientKey
    /// The connection the call came on.
    private let connection: Int
    /// The grants of the accounts the call covers.
    private let accounts: [AccessGrant]
    /// Step 2 run again.
    private let reapproval: CallReapproval

    /// Reads of `hub` for `client`'s call on `connection` covering `accounts`, with step 2 run again by `reapproval`;
    /// only the dispatcher builds them.
    init(hub: EventHub, client: ClientKey, connection: Int, accounts: [AccessGrant], reapproval: CallReapproval) {
        self.hub = hub
        self.client = client
        self.connection = connection
        self.accounts = accounts
        self.reapproval = reapproval
    }

    /// The error a wait answers when a change of access left its client's grant none of its accounts (4.6, 15.5):
    /// step 2's refusal of the call's client now, `client_not_approved` after a revocation.
    package func refusalAfterAccessChange() async -> ToolError {
        await reapproval.refusal()
    }

    /// Whether `room` on `account` is visible to the client's grant now (4.6, 4.10): the grant view the hub applies
    /// after every wait, for a body that waited and must not answer from a room the grant hid, or an account it
    /// stopped covering, while it waited.
    package func visibleNow(_ room: RoomId, on account: AccountKey) async -> Bool {
        await hub.visible(room, to: client, on: account)
    }

    /// Waits for events of `kinds` after the cursor `after` (from now when `nil`) on every covered account, at most
    /// `timeout` of the injected clock (8.5).
    package func wait(kinds: Set<EventKindName>, includeMyOwn: Bool, after: String?, timeout: Duration) async throws(ToolError) -> EventWaitResult {
        try await wait(EventFilter(kinds: kinds, includeMyOwn: includeMyOwn), after: after, timeout: timeout)
    }

    /// Waits for the events `filter` keeps on the covered accounts it names (every covered account when it names none),
    /// after the cursor `after`, at most `timeout` of the injected clock (8.5, 15.5).
    package func wait(_ filter: EventFilter, after: String?, timeout: Duration) async throws(ToolError) -> EventWaitResult {
        let covered = filter.accounts.map { named in accounts.filter { named.contains($0.user) } } ?? accounts
        return try await hub.wait(
            EventWaitRequest(
                client: client, connection: connection, accounts: covered, kinds: filter.kinds, includeMyOwn: filter.includeMyOwn, after: after,
                timeout: timeout, conversations: filter.conversations, people: filter.people, maxEvents: filter.maxEvents))
    }
}

/// Step 2 run again for a call whose client's access changed while it waited (agent access 4.6, 15.5): the refusal the
/// call would get if it came now. The server builds it, since only the server knows the connection's measured client and
/// records an unapproved client's request.
package struct CallReapproval: Sendable {
    /// The refusal now.
    let refusal: @Sendable () async -> ToolError

    /// Step 2 run again by `refusal`.
    init(_ refusal: @escaping @Sendable () async -> ToolError) {
        self.refusal = refusal
    }
}

/// What a wait keeps (agent access 15.5): its kinds (refining kinds and `messages_missing` are added), whether the
/// user's own events are included, and the accounts, conversations and senders it narrows to.
package struct EventFilter: Sendable, Hashable {
    package let kinds: Set<EventKindName>
    /// Whether the user's own events are included.
    package let includeMyOwn: Bool
    /// The accounts by user ID, `nil` for every covered one.
    package let accounts: Set<UserId>?
    /// The conversations, `nil` for every one.
    package let conversations: Set<RoomId>?
    /// The senders, `nil` for everyone.
    package let people: Set<UserId>?
    /// The most events one answer carries.
    package let maxEvents: Int

    package init(
        kinds: Set<EventKindName>, includeMyOwn: Bool, accounts: Set<UserId>? = nil, conversations: Set<RoomId>? = nil, people: Set<UserId>? = nil,
        maxEvents: Int = EventHub.maximumEvents
    ) {
        self.kinds = kinds
        self.includeMyOwn = includeMyOwn
        self.accounts = accounts
        self.conversations = conversations
        self.people = people
        self.maxEvents = maxEvents
    }
}
