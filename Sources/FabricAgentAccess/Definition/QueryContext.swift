package import FabricCore
package import FabricMCP
package import FabricRuntime
package import FabricSearch
package import FabricSync
package import FabricStore
package import FabricWork
internal import os

/// Handed to query bodies (agent access 5.4). Every member reads; nothing here submits a command another person could
/// see. The framework builds it after the dispatcher's checks, so a body sees only the account and rooms those checks
/// resolved.
package struct QueryContext: Sendable {
    /// The approved client making the call.
    package let client: ApprovedClient
    /// Read-only device preferences of this Mac (`registry.sqlite`'s `device_preference`), by typed key, only for keys
    /// conforming to `AgentReadablePreference` (agent access 5.4, 6.0).
    package let device: DeviceReads
    /// The grant of the account the dispatcher resolved, when the tool names one or the client has one account.
    private let resolved: AccountReads?
    /// Every granted account the call covers.
    package let accounts: [AccountReads]
    /// The rooms the room gates resolved and checked, by the name of the argument that named them.
    private let gatedRooms: [FieldName: GatedRoom]
    /// The conversation a room gate resolved, when the call has one: the first by field name (a file step names it,
    /// 7.7).
    var gatedRoom: RoomId? {
        gatedRooms.sorted { $0.key.rawValue < $1.key.rawValue }.first?.value.room
    }
    /// Characters left in this result (5.10).
    package let budget: ResultBudget
    /// Progress for the call; does nothing when the client sent no progress token.
    package let progress: CallProgress
    /// Submits only kinds registered `.localOnly` whose values resolve to `read` (4.2 rule 6).
    package let local: LocalCommands
    /// Extra rate charges for what a query body does beyond its tool's class (`search_messages` asking the server, 5.4).
    package let charges: QueryCharges
    /// Present only when an argument raised the scope and the resolved grant holds it; submits only payloads of the
    /// raising rule's class (4.2 rule 6).
    package let raised: RaisedCommands?
    /// The event hub over the accounts the call covers, for `wait_for_events` (5.4, 8.5).
    package let events: EventReads
    /// The source of the resolved account's keys, for `tokens()`.
    private let keys: any AccessKeySource
    /// The catalog's gates: what an account or a conversation does not offer, and why (15.1, 15.3).
    package let offers: ToolOffers
    /// The process's continuous clock, the host's injected one in a test host, for a body that paces its own steps
    /// (`fixture_long`, 7.3).
    package let clock: QueryClock
    /// The agent start and clock media handles are issued on (4.8, 9).
    package let media: MediaHandleClock

    /// A context; only the dispatcher builds one.
    init(
        client: ApprovedClient, device: DeviceReads, resolved: AccountReads?, accounts: [AccountReads], gatedRooms: [FieldName: GatedRoom],
        budget: ResultBudget, progress: CallProgress, local: LocalCommands, charges: QueryCharges, raised: RaisedCommands?, events: EventReads,
        keys: any AccessKeySource, offers: ToolOffers, clock: QueryClock, media: MediaHandleClock
    ) {
        self.charges = charges
        self.media = media
        self.offers = offers
        self.clock = clock
        self.events = events
        self.client = client
        self.device = device
        self.resolved = resolved
        self.accounts = accounts
        self.gatedRooms = gatedRooms
        self.budget = budget
        self.progress = progress
        self.local = local
        self.raised = raised
        self.keys = keys
    }

    /// Seals and opens this client's tokens on the resolved account (4.8); a call that resolved no account has none.
    package func tokens() async throws(ToolError) -> AccessTokens {
        let account = try account()
        return AccessTokens(client: client.key, account: account.grant.account, keys: try await keys.keys(for: account.grant.account))
    }

    /// The same context for a command body: `raised` absent, since a plan is checked as a plan.
    var withoutRaised: QueryContext {
        QueryContext(
            client: client, device: device, resolved: resolved, accounts: accounts, gatedRooms: gatedRooms, budget: budget, progress: progress, local: local,
            charges: charges, raised: nil, events: events, keys: keys, offers: offers, clock: clock, media: media)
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

    /// The account's message search (15.17): the engine's reader, coverage, directories, message assembly and server
    /// search, behind `MessageSearchSource`. A composition with no search engine answers `search_unavailable`.
    package func messageSearch() async throws(ToolError) -> any MessageSearchSource {
        try await source.messageSearch(under: grant)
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

    /// The room an alias names and the servers to join it through, as the account's homeserver answers (6.2), for a
    /// conversation the account may not have joined yet; an unknown alias is `conversation_not_found`. It names a room
    /// without resolving it for reading: a body reads a room only through `visibleRoom`.
    package func resolve(_ alias: RoomAlias) async throws(ToolError) -> ResolvedAlias {
        try await source.resolve(alias, under: grant)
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

/// The process's continuous clock as a query body paces its own steps on it (agent access 7.3): the injected clock in a
/// test host, so a body's step lasts exactly as long as the test advances it. A sleep runs outside the call's activity
/// assertion, as every wait does (5.9 step 12), and ends early when the call is cancelled (`notifications/cancelled`
/// cancels the body's task), so a body that checks the answer stops within the step it was in.
///
/// ```swift
/// guard await context.clock.sleep(for: .milliseconds(input.stepMilliseconds)) == .elapsed else { return partial }
/// ```
package struct QueryClock: Sendable {
    /// The clock.
    private let clock: any Clock<Duration>
    /// The tracked activity the call's tasks belong to, so a test host's settle sees a body's own children.
    private let activity: Activity
    /// The call's activity assertion, released while the body sleeps.
    private let assertion: CallAssertion

    /// The clock of a call on `time`'s continuous clock and activity; only the dispatcher builds one.
    init(time: TimeSource, assertion: CallAssertion) {
        clock = time.continuous
        activity = time.activity
        self.assertion = assertion
    }

    /// Sleeps `duration` on the clock outside the call's activity assertion: `elapsed` once it passed, `cancelled` when
    /// the call was cancelled first.
    package func sleep(for duration: Duration) async -> QueryClockSleep {
        let clock = clock
        let slept = try? await assertion.outside { () async throws(ToolError) -> Bool in
            do {
                try await clock.sleep(for: duration)
                return true
            } catch {
                return false
            }
        }
        return slept == true ? .elapsed : .cancelled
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

/// How a `QueryClock` sleep ended.
package enum QueryClockSleep: Sendable, Hashable {
    /// The duration passed.
    case elapsed
    /// The call was cancelled first.
    case cancelled
}

/// Where `AccountReads` reads (agent access 6.0, 6.1, 4.10): the agent's composition backs it with
/// `ProcessAccountSources` over `ProcessAccess`; the framework tests with doubles.
package protocol AccountReadSource: Sendable {
    /// The scope of `grant`'s account: its readers, the build's migrations and the grant's room filter.
    func scope(under grant: AccessGrant) async throws(ToolError) -> AccountReadScope
    /// The room `reference` names when `grant` shows it and the account's membership is one of `memberships`.
    func visibleRoom(_ reference: ConversationRef, in memberships: Set<OwnMembership>, under grant: AccessGrant) async throws(ToolError) -> VisibleRoom
    /// The room of `event` when the store holds the event and `grant` shows its room; `event_not_found` otherwise.
    func visibleRoom(ofEvent event: EventId, under grant: AccessGrant) async throws(ToolError) -> VisibleRoom
    /// The homeserver reads of `grant`'s account (6.2).
    func directory(under grant: AccessGrant) async throws(ToolError) -> DirectoryReads
    /// `grant`'s account's standing now (15.1).
    func standing(under grant: AccessGrant) async -> AccountStanding?
    /// The room `alias` names and its servers, as `grant`'s homeserver answers.
    func resolve(_ alias: RoomAlias, under grant: AccessGrant) async throws(ToolError) -> ResolvedAlias
    /// `person`'s profile, as `grant`'s homeserver answers.
    func profile(of person: UserId, under grant: AccessGrant) async throws(ToolError) -> ProfileLookup
    /// Whether a homeserver read of `grant`'s account that has not answered yet waits for an owner (2.4, 6.2): no
    /// episode's sender yet, or a rejected token whose refresh the owner has not made.
    func awaitsOwner(under grant: AccessGrant) async -> Bool
    /// `grant`'s account's message search (15.17).
    func messageSearch(under grant: AccessGrant) async throws(ToolError) -> any MessageSearchSource
}

extension AccountReadSource {
    /// No search engine in this composition: `search_unavailable`, retryable, as when the index cannot answer (15.17),
    /// so a program tries again later instead of reporting a fault.
    package func messageSearch(under grant: AccessGrant) async throws(ToolError) -> any MessageSearchSource {
        throw .domain(SearchMessagesFailure.searchUnavailable, filling: FailureValues())
    }
}

/// A media handle a read opened (agent access 4.8): what it seals and its event's room as the grant shows it now.
package struct ResolvedMedia: Sendable, Hashable {
    /// The event, file and encryption info the handle sealed.
    package let reference: MediaReference
    /// The event's room, resolved at this read.
    package let room: VisibleRoom
}

/// This Mac's device preferences as a body reads them (agent access 5.4, 6.0): by typed key, and only for keys
/// conforming to `AgentReadablePreference`, an explicit list, so a body cannot read a value nobody chose to show an
/// agent. These are this Mac's settings, not account data, and name no room, so no grant filters them. Preferences that
/// cannot be read are an `internal_fault`, since no account is unavailable.
///
/// ```swift
/// let delivery = try await context.device.value(BackgroundDeliveryPreference.self)
/// ```
package struct DeviceReads: Sendable {
    /// Where the preferences are read.
    private let source: any DevicePreferenceSource

    /// Reads from `source`.
    package init(source: any DevicePreferenceSource) {
        self.source = source
    }

    /// The current value of `key`.
    package func value<Key: AgentReadablePreference>(_ key: Key.Type) async throws(ToolError) -> Key.Reading {
        do {
            return try await Key.reading(from: try await source.preferences())
        } catch {
            Log.agentAccess.error("this Mac's device preferences could not be read: \(cases: error)")
            throw .internalFault(FaultReference.logged("this Mac's device preferences could not be read"))
        }
    }
}

/// Where `DeviceReads` reads (agent access 6.0): the process's `DevicePreferences` in every composition.
package protocol DevicePreferenceSource: Sendable {
    /// The open device preferences.
    func preferences() async throws(StoreFailure) -> DevicePreferences
}

/// The process's open preferences are their own source.
extension DevicePreferences: DevicePreferenceSource {
    /// This actor.
    package nonisolated func preferences() async throws(StoreFailure) -> DevicePreferences {
        self
    }
}

/// A conversation a room gate resolved through the grant's resolver (4.10) and checked, with the capabilities read
/// once for the check.
package struct GatedRoom: Sendable, Equatable {
    /// The room.
    package let room: RoomId
    /// What the account may do there.
    package let capabilities: RoomCapabilities

    /// A gated room.
    package init(room: RoomId, capabilities: RoomCapabilities) {
        self.room = room
        self.capabilities = capabilities
    }
}

/// The characters a result may still use (5.10): at most 48,000 per result, below Claude Code's spill to a file.
package struct ResultBudget: Sendable, Hashable {
    /// The bound of one result's text.
    package static let maximumCharacters = 48_000

    /// The characters this result may use.
    package let characters: Int

    /// The full budget of a fresh call.
    package static let full = ResultBudget(characters: maximumCharacters)
}

/// The local submissions of a query body (agent access 5.4, 6.4): kinds registered `.localOnly`, which change nothing
/// for anyone else (`sync.fillHistory`), each value checked by the gateway to resolve to `read`.
package struct LocalCommands: Sendable {
    /// The gateway and the call's parts; absent for a call that resolved no account.
    private let submitter: QuerySubmitter?
    /// The call's activity assertion, let go while a submission is followed.
    private let assertion: CallAssertion

    /// Local submissions through `submitter`, followed outside `assertion`.
    init(submitter: QuerySubmitter?, assertion: CallAssertion) {
        self.submitter = submitter
        self.assertion = assertion
    }

    /// Submits `payload`, on `room`'s lane when given; a value of another kind or class is `internal_fault` with nothing
    /// submitted.
    package func submit<Payload: RegisteredCommandPayload>(_ payload: Payload, in room: VisibleRoom?) async throws(ToolError) -> CommandID {
        guard let submitter else {
            throw .internalFault(FaultReference.logged("a local submission on a call that resolved no account"))
        }
        return try await submitter.gateway.submitFromQuery(try CommandDrafts().prepare(payload, in: room), rule: .local, call: submitter.call)
    }

    /// Submits each of `payloads` by its key once (6.4: one history fill per gap): a key whose last submission on the
    /// account is still running joins it instead of submitting again. Then follows them all on the account's change feed
    /// for up to `wait` of the injected clock, outside the call's activity assertion, reporting their measured progress
    /// to `progress`; answers whether every one ended within the wait. A value of another kind or class is
    /// `internal_fault` with nothing more submitted.
    package func submitOnce<Payload: RegisteredCommandPayload>(
        _ payloads: [(key: String, payload: Payload)], in room: VisibleRoom?, following wait: Duration, progress: CallProgress
    ) async throws(ToolError) -> Bool {
        guard let submitter else {
            throw .internalFault(FaultReference.logged("a local submission on a call that resolved no account"))
        }
        var submissions: [OnceSubmission] = []
        for (key, payload) in payloads {
            submissions.append(OnceSubmission(key: key, prepared: try CommandDrafts().prepare(payload, in: room)))
        }
        return try await submitter.gateway.submitOnceFromQuery(
            submissions, rule: .local, call: submitter.call, wait: wait, progress: progress, outside: assertion)
    }
}

/// The raised submissions of a query body (agent access 5.5): present only when a raising argument is true and the
/// resolved grant holds the raised scope and class; every value must resolve to exactly the rule's class.
package struct RaisedCommands: Sendable {
    /// The gateway and the call's parts.
    private let submitter: QuerySubmitter
    /// The raising rule's class.
    private let actionClass: ActionClass
    /// The call's audit, which a raised submission tells so that step 16 lists the call: it changed something.
    private let audit: CallAudit

    /// Raised submissions in `actionClass` through `submitter`, noted in `audit`.
    init(submitter: QuerySubmitter, actionClass: ActionClass, audit: CallAudit) {
        self.submitter = submitter
        self.actionClass = actionClass
        self.audit = audit
    }

    /// Submits `payload`, on `room`'s lane when given; a value of another class is `internal_fault` with nothing
    /// submitted.
    package func submit<Payload: RegisteredCommandPayload>(_ payload: Payload, in room: VisibleRoom?) async throws(ToolError) -> CommandID {
        let command = try await submitter.gateway.submitFromQuery(try CommandDrafts().prepare(payload, in: room), rule: .raised(actionClass), call: submitter.call)
        audit.operation(command)
        return command
    }
}

/// The gateway with a query call's parts.
struct QuerySubmitter: Sendable {
    /// The gateway.
    let gateway: CommandGateway
    /// The call.
    let call: QuerySubmissionCall
}

/// Extra rate charges a query body takes (agent access 5.4, 12.1): the class's bucket, then its daily quota on the
/// resolved account, as a command's extra charges are taken. A refused charge is `rate_limited` and the body does not do
/// what it would have charged for.
package struct QueryCharges: Sendable {
    /// The gateway and the call's parts; absent for a call that resolved no account.
    private let submitter: QuerySubmitter?

    /// Charges through `submitter`.
    init(submitter: QuerySubmitter?) {
        self.submitter = submitter
    }

    /// Takes one charge of `rateClass` for the call's client and account.
    package func take(_ rateClass: AccessRateClass) async throws(ToolError) {
        guard let submitter else {
            throw .internalFault(FaultReference.logged("a query charged an extra class on a call that resolved no account"))
        }
        if case .refused(let delay) = await submitter.gateway.limiter.take(rateClass, for: submitter.call.client) {
            throw .rateLimited(retryAfter: delay)
        }
        if case .refused(let delay) = await submitter.gateway.quotas.charge([rateClass], client: submitter.call.client, account: submitter.call.grant.account) {
            throw .rateLimited(retryAfter: delay)
        }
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
    /// The hub.
    private let hub: EventHub
    /// The client making the call.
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
    /// The kinds named.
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

    /// A filter from its parts.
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
