internal import FabricJSON
package import FabricCore
package import FabricRuntime
package import FabricSync

/// Where the hub reads one account's arrival journal (agent access 8.2, 8.4). The agent's composition backs it with the
/// account store's `ArrivalJournalRead` and the facts the discriminators need (W12.7e); the tests back it in memory.
package protocol ArrivalJournalSource: Sendable {
    /// The journal's epoch and the oldest sequence it keeps, or that it is not written.
    func state(of account: AccountKey) async throws(ToolError) -> ArrivalJournalState
    /// The rows after `seq`, oldest first, at most `limit`, never past the settled watermark (8.2), with the watermark.
    func arrivals(of account: AccountKey, after seq: Int64, limit: Int) async throws(ToolError) -> ArrivalPage
    /// The settled watermark now: where a wait without a cursor starts.
    func watermark(of account: AccountKey) async throws(ToolError) -> Int64
}

/// One read of a journal (agent access 8.2).
package struct ArrivalPage: Sendable, Hashable {
    /// The rows, oldest first.
    package let arrivals: [JournalArrival]
    /// The newest sequence a reader may read now (the settled watermark).
    package let watermark: Int64

    /// A page.
    package init(arrivals: [JournalArrival], watermark: Int64) {
        self.arrivals = arrivals
        self.watermark = watermark
    }
}

/// The senders an account ignores (agent access 4.10, `m.ignored_user_list`): their arrivals are dropped before any kind
/// derives a payload, so an ignored person never wakes a model or reaches a route.
package protocol IgnoredSenders: Sendable {
    /// The users `account` ignores now.
    func ignored(on account: AccountKey) async -> Set<UserId>
}

/// Whether a room is visible to a client's current grant (agent access 4.10): the grant view each consumer's arrivals
/// pass before derivation. `AgentAccessGrants` answers it from the verified grants and the room facts.
package protocol EventVisibility: Sendable {
    /// Whether `room` on `account` is visible to `client`'s current grant.
    func roomVisible(_ room: RoomId, to client: ClientKey, on account: AccountKey) async -> Bool
    /// Whether `client`'s current grant covers `account` at all (4.6: a revoked or unticked account is dropped from a
    /// pending wait).
    func covers(_ account: AccountKey, for client: ClientKey) async -> Bool
}

/// The verified grants answer the grant view.
extension AgentAccessGrants: EventVisibility {
    /// Whether a verified grant of `client` names `account`; agent access off or an unverified anchor covers nothing.
    package func covers(_ account: AccountKey, for client: ClientKey) async -> Bool {
        guard case .verified(let set) = await current() else {
            return false
        }
        return set.grant(of: client, on: account) != nil
    }
}

/// One `wait_for_events` call as the mechanism takes it (agent access 8.5): the tool resolves the accounts, the kinds
/// and the applied timeout (W12.8's body); the hub does the rest.
package struct EventWaitRequest: Sendable {
    /// The client.
    package let client: ClientKey
    /// The connection, for the per-connection bound.
    package let connection: Int
    /// The accounts the filter covers, each with its user ID.
    package let accounts: [AccessGrant]
    /// The kinds the filter names (refining kinds and `messages_missing` are added).
    package let kinds: Set<EventKindName>
    /// Whether the user's own events are included.
    package let includeMyOwn: Bool
    /// The cursor the call passed, or `nil` to start from now.
    package let after: String?
    /// The applied timeout; zero answers at once.
    package let timeout: Duration
    /// The conversations the filter keeps, `nil` for every one: an event of another conversation, or of none, is not
    /// the wait's.
    package let conversations: Set<RoomId>?
    /// The senders the filter keeps, `nil` for everyone.
    package let people: Set<UserId>?
    /// The most events one answer carries, at most `EventHub.maximumEvents`; the cursor stops at the last one returned.
    package let maxEvents: Int

    /// A request.
    package init(
        client: ClientKey, connection: Int, accounts: [AccessGrant], kinds: Set<EventKindName>, includeMyOwn: Bool, after: String?, timeout: Duration,
        conversations: Set<RoomId>? = nil, people: Set<UserId>? = nil, maxEvents: Int = EventHub.maximumEvents
    ) {
        self.client = client
        self.connection = connection
        self.accounts = accounts
        self.kinds = kinds
        self.includeMyOwn = includeMyOwn
        self.after = after
        self.timeout = timeout
        self.conversations = conversations
        self.people = people
        self.maxEvents = min(max(maxEvents, 1), EventHub.maximumEvents)
    }

    /// Whether the filter's conversations and people keep `arrival`. A gap has no sender, and the people filter never
    /// drops it: gaps are always told to a filter that covers the conversation (8.3), so a wait on bob's messages learns
    /// that some of them may be missing.
    func keeps(_ arrival: JournalArrival) -> Bool {
        if let conversations {
            guard let room = arrival.room, conversations.contains(room) else {
                return false
            }
        }
        if let people, arrival.source != .gap {
            guard let sender = arrival.sender, people.contains(sender) else {
                return false
            }
        }
        return true
    }
}

/// What a wait answers (agent access 8.5, 15.5).
package struct EventWaitResult: Sendable, Hashable {
    /// The events, oldest first per account.
    package let events: [AccessEvent]
    /// The cursor to pass as `after` next.
    package let cursor: String
    /// How many events were lost because the cursor was older than the journal's oldest row.
    package let skippedEvents: Int64
    /// Why the wait ended: it answered, or a narrowing left the client's grant no account of the wait (4.6), which the
    /// tool answers `client_not_approved` through the call's step 2, the only place that knows the connection's measured
    /// client and records its request.
    package let end: EventWaitEnd
    /// Whether the answer was full and more events of the wait were already waiting after its cursor (`more_available`),
    /// decided by the events found, before any fold: a fold that counts several arrivals as one event never hides them.
    package let more: Bool

    /// A result from its parts.
    package init(events: [AccessEvent], cursor: String, skippedEvents: Int64, end: EventWaitEnd = .answered, more: Bool = false) {
        self.events = events
        self.cursor = cursor
        self.skippedEvents = skippedEvents
        self.end = end
        self.more = more
    }
}

/// How a wait ended (agent access 4.6, 8.5).
package enum EventWaitEnd: Sendable, Hashable {
    /// It answered with what it found, or at its timeout.
    case answered
    /// The client's grant no longer covers any account of the wait: no event is returned.
    case noGrantLeft
}

/// What one push pass found for an account (agent access 8.6, 8.7): each event's touched resources and whether it
/// changed the conversation list, with the room it happened in for the grant view, and what a channel push of it needs.
package struct PushedChange: Sendable, Hashable {
    /// The account.
    package let account: AccountKey
    /// The room, when the event has one.
    package let room: RoomId?
    /// The resources it changed.
    package let touches: [ResourceURI]
    /// Whether it changed the conversation list.
    package let changesConversationList: Bool
    /// The kind that claimed it.
    package let kind: EventKindName
    /// Its place in the account's journal.
    package let position: EventPosition
    /// Who caused it, when someone did.
    package let sender: UserId?
    /// The event, when the arrival is one.
    package let event: EventId?
    /// Whether the user caused it (never pushed on a channel, 8.3).
    package let fromMe: Bool
    /// Its channel line when its kind pushes it (8.7).
    package let channel: ChannelLine?
    /// The start of its message's text, for a push that carries names and text.
    package let preview: String?
    /// Whether it is the arrival that turns encryption on in its room (`m.room.encryption`), which hides the room from
    /// a grant without encrypted conversations (4.10 "Mid-session"); `touches` is then the room's conversation resource.
    package var turnsEncryptionOn = false
}

/// The event hub (agent access 8.4, 8.5): every route reads the arrival journal through it, so a later kind reaches
/// every route with no route code.
///
/// A wait reads each account's journal after its cursor (at most 200 rows a read, never past the settled watermark),
/// drops arrivals whose sender the account ignores and those the client's grant cannot see, then derives each remaining
/// arrival once (the most refined kind first; the first payload claims it) and keeps the events its filter matches.
/// It answers at once when it found any; otherwise it waits on the injected clock for the next journal change, reads
/// again after the 50 ms coalescing window (so a flood of signals costs one read), and once it finds events waits the
/// 150 ms gather window so a burst comes back together, or answers at its timeout with none. Arrivals that do not match
/// advance the cursor without waking the caller.
///
/// At most 4 pending waits per connection, 8 per client and 32 per process; one more is `too_many_waits`. A pending
/// wait holds no activity assertion and no execution slot.
package actor EventHub {
    /// The window that folds a burst of journal changes into one read (BB 6.6).
    package static let coalescing = Duration.milliseconds(50)
    /// The window after the first matching events, so a burst comes back together (8.5).
    package static let gather = Duration.milliseconds(150)
    /// The most events one answer carries; the cursor stops at the last one returned.
    package static let maximumEvents = 100

    /// The kinds, in the order they are tried.
    private let kinds: [AnyEventKind]
    /// The catalog, for the filters' expansion.
    private let catalog: AccessCatalog
    /// The journals.
    private let journal: any ArrivalJournalSource
    /// The ignore lists.
    private let ignored: any IgnoredSenders
    /// The grant view.
    private let visibility: any EventVisibility
    /// The store reads a derivation makes, per account.
    private let reads: @Sendable (AccountKey) -> any DerivationReads
    /// The accounts' token keys, for cursors.
    private let keys: any AccessKeySource
    /// The clock the windows and timeouts run on.
    private let clock: OpenedClock
    /// Moved by every journal change.
    private let changed = WakeSignal()
    /// The pending waits.
    private var pending: [Int: PendingWait] = [:]
    /// The next wait's number.
    private var nextWait = 0
    /// Each account's derived arrivals by sequence, so a burst read by several waiters is derived once.
    private var derived: [AccountKey: [Int64: DerivedArrival]] = [:]
    /// Each account's push position, for the accounts some feed covers.
    private var pushPositions: [AccountKey: EventPosition] = [:]

    /// A hub over `catalog`'s kinds reading `journal`.
    package init(
        catalog: AccessCatalog, journal: any ArrivalJournalSource, ignored: any IgnoredSenders, visibility: any EventVisibility,
        reads: @escaping @Sendable (AccountKey) -> any DerivationReads, keys: any AccessKeySource, time: TimeSource
    ) {
        self.catalog = catalog
        kinds = catalog.eventKinds
        self.journal = journal
        self.ignored = ignored
        self.visibility = visibility
        self.reads = reads
        self.keys = keys
        clock = OpenedClock.continuous(of: time)
    }

    /// An account's journal changed (its change source, or the runtime's safety pass): every pending wait reads again.
    package func journalChanged(_ account: AccountKey) {
        changed.notify()
    }

    /// Agent access changed (4.6, `agentAccessChanged`): every pending wait applies its client's current grant at once,
    /// dropping the accounts and conversations it no longer covers from its filter, cursor and gathered events, and ends
    /// when no account is left.
    package func accessChanged() {
        changed.notify()
    }

    /// Whether `room` on `account` is visible to `client`'s current grant (the push routes' grant view).
    package func visible(_ room: RoomId, to client: ClientKey, on account: AccountKey) async -> Bool {
        await visibility.roomVisible(room, to: client, on: account)
    }

    /// How many waits are pending.
    package var pendingCount: Int {
        pending.count
    }

    /// The state event whose arrival turns encryption on in a room.
    private static let encryptionType = "m.room.encryption"

    /// Runs one wait (8.5). Before each read and before it answers, the wait applies its client's current grant (4.6):
    /// an account the grant no longer covers leaves the filter and the cursor, gathered events of it or of a conversation
    /// the grant now hides are dropped, and a wait with no account left ends as `noGrantLeft` with no events.
    package func wait(_ original: EventWaitRequest) async throws(ToolError) -> EventWaitResult {
        var request = original
        let ticket = try register(request)
        defer {
            pending[ticket] = nil
        }
        let tokens = try await tokens(for: request)
        let expanded = catalog.expandedKinds(request.kinds)
        var positions: [AccountKey: EventPosition] = [:]
        var skipped: Int64 = 0
        var opened: [AccountKey: EventPosition] = [:]
        if let after = request.after {
            opened = try EventCursor.open(after, tokens: tokens)
        }
        for grant in request.accounts {
            let state = try await journal.state(of: grant.account)
            let epoch: ArrivalEpoch?
            switch state {
            case .open(let current, _): epoch = current
            case .notWritten: epoch = nil
            }
            guard let position = opened[grant.account] else {
                positions[grant.account] = EventPosition(epoch: epoch, seq: try await journal.watermark(of: grant.account))
                continue
            }
            switch try EventCursor.start(from: position, in: state) {
            case .after(let seq):
                positions[grant.account] = EventPosition(epoch: epoch, seq: seq)
            case .skipped(let seq, let lost):
                positions[grant.account] = EventPosition(epoch: epoch, seq: seq)
                skipped &+= lost
            }
        }
        let deadline = clock.now.advanced(by: request.timeout)
        var found: [CollectedEvent] = []
        var more = false
        while true {
            let generation = changed.generation
            guard let narrowed = await narrow(request, positions: positions, found: found) else {
                return try EventWaitResult(events: [], cursor: EventCursor.seal(positions, tokens: tokens), skippedEvents: skipped, end: .noGrantLeft)
            }
            request = narrowed.request
            positions = narrowed.positions
            found = narrowed.found
            let pass = try await collect(request, expanded: expanded, from: positions, room: request.maxEvents &- found.count)
            positions = pass.positions
            found += pass.events
            more = pass.more
            skipped &+= pass.skipped
            if !found.isEmpty || clock.now >= deadline {
                return try await answer(request, positions: positions, found: found, tokens: tokens, skipped: skipped, more: more)
            }
            switch await clock.wait(until: deadline, or: changed, since: generation) {
            case .cancelled:
                return try await answer(request, positions: positions, found: found, tokens: tokens, skipped: skipped, more: more)
            case .deadline:
                continue
            case .signalled:
                guard let signalled = await narrow(request, positions: positions, found: found) else {
                    return try EventWaitResult(events: [], cursor: EventCursor.seal(positions, tokens: tokens), skippedEvents: skipped, end: .noGrantLeft)
                }
                request = signalled.request
                positions = signalled.positions
                found = signalled.found
                try? await clock.sleep(until: min(clock.now.advanced(by: Self.coalescing), deadline))
                let next = try await collect(request, expanded: expanded, from: positions, room: request.maxEvents &- found.count)
                positions = next.positions
                found += next.events
                more = next.more
                skipped &+= next.skipped
                if !found.isEmpty, found.count < request.maxEvents {
                    try? await clock.sleep(until: min(clock.now.advanced(by: Self.gather), deadline))
                    let gathered = try await collect(request, expanded: expanded, from: positions, room: request.maxEvents &- found.count)
                    positions = gathered.positions
                    found += gathered.events
                    more = gathered.more
                    skipped &+= gathered.skipped
                }
            }
        }
    }

    /// Starts push passes for `accounts` from their current watermark (a feed now covers them, 8.6).
    package func startPushing(_ accounts: [AccountKey]) async {
        for account in accounts where pushPositions[account] == nil {
            guard let state = try? await journal.state(of: account), let watermark = try? await journal.watermark(of: account) else {
                continue
            }
            switch state {
            case .open(let epoch, _): pushPositions[account] = EventPosition(epoch: epoch, seq: watermark)
            case .notWritten: pushPositions[account] = EventPosition(epoch: nil, seq: watermark)
            }
        }
    }

    /// The kind name of a change that only ends subscriptions (`turnsEncryptionOn`): no route pushes it as an event.
    static let encryptionTurnedOn: EventKindName = "encryption_turned_on"

    /// One push pass over `account` (8.6): the events since the last pass, derived once, as the resources they touched;
    /// the ignore list applies, the grant view is the router's (per feed). An account no feed covers answers nothing;
    /// one whose position could not be taken when its feed started takes it here and answers nothing this pass.
    ///
    /// Every event a read of the account's events resource returns changes that resource (9: "changed by every kind"),
    /// whatever its kind touches besides, so it comes first in each change's touches: a kind added later reaches the
    /// resource's subscribers with no code of its own. The user's own events are left out of that read (it never sets
    /// `include_my_own`, 8.3), so they do not change it.
    ///
    /// The arrival that turns encryption on in a room (its fact `turnsEncryptionOn`: the `m.room.encryption` the store
    /// took the room's encryption settings from, DC 9.4) is also a change of its own, whoever sent it, so the router ends
    /// the subscriptions of the grants it hides the room from (4.10). Any later `m.room.encryption` in the room is not,
    /// whatever its `prev_content` says or leaves out: the room was already encrypted, so every grant it is hidden from
    /// was hidden from it before (4.6).
    package func pushPass(_ account: AccountKey, user: UserId) async -> [PushedChange] {
        guard var position = pushPositions[account] else {
            // A feed covers the account but its push position was never taken (the journal could not be read when the
            // feed started): it is taken now, so pushes resume from this change on, instead of never for the life of
            // the connection.
            await startPushing([account])
            return []
        }
        // A position taken before the journal was written takes its epoch once it is, as a wait's does (`collect`), so
        // the cursor a channel push carries resumes in that journal instead of reading it from its first row.
        if position.epoch == nil, case .open(let epoch, _)? = try? await journal.state(of: account) {
            position = EventPosition(epoch: epoch, seq: position.seq)
        }
        var changes: [PushedChange] = []
        let ignoredSenders = await ignored.ignored(on: account)
        while true {
            guard let page = try? await journal.arrivals(of: account, after: position.seq, limit: AccessLimits.journalRead) else {
                break
            }
            for arrival in page.arrivals {
                let ignored = arrival.sender.map(ignoredSenders.contains) ?? false
                let derived: DerivedArrival?
                if ignored {
                    derived = nil
                } else {
                    do throws(ToolError) {
                        derived = try await derive(arrival, user: user)
                    } catch {
                        // Leave this arrival for the next pass if its account store could not be read.
                        pushPositions[account] = position
                        return changes
                    }
                }
                position = EventPosition(epoch: position.epoch, seq: arrival.seq)
                if arrival.type == Self.encryptionType, arrival.facts.turnsEncryptionOn, let room = arrival.room {
                    changes.append(
                        PushedChange(
                            account: account, room: room, touches: Array(ConversationResource.touched(by: arrival, account: user).prefix(1)),
                            changesConversationList: false, kind: Self.encryptionTurnedOn, position: position, sender: arrival.sender,
                            event: arrival.event, fromMe: arrival.flags.contains(.fromMe), channel: nil, preview: nil, turnsEncryptionOn: true))
                }
                guard let event = derived, let payload = event.payload else {
                    continue
                }
                let fromMe = arrival.flags.contains(.fromMe)
                let events = fromMe ? [] : [EventsResource.touched(account: user)]
                changes.append(
                    PushedChange(
                        account: account, room: arrival.room, touches: events + payload.touches, changesConversationList: payload.changesConversationList,
                        kind: event.kind ?? MessagesMissingEvent.name, position: position, sender: arrival.sender, event: arrival.event, fromMe: fromMe,
                        channel: payload.channel, preview: Self.preview(of: payload.payload)))
            }
            if page.arrivals.count < AccessLimits.journalRead {
                break
            }
        }
        pushPositions[account] = position
        return changes
    }

    /// The cursor a channel push of `change` carries for `client` (8.7): sealed for the client and the account, just
    /// before `from` (the push's own event, or the first one a throttle folded into it), so `wait_for_events` with it
    /// returns that event and what came after; `nil` when the account's keys cannot be read.
    package func pushCursor(for client: ClientKey, account: AccountKey, before from: EventPosition) async -> String? {
        guard let keys = try? await keys.keys(for: account) else {
            return nil
        }
        let tokens = [account: AccessTokens(client: client, account: account, keys: keys)]
        return try? EventCursor.seal([account: EventPosition(epoch: from.epoch, seq: from.seq &- 1)], tokens: tokens)
    }

    /// The `text_preview` of an encoded payload's message, when it has one.
    private static func preview(of payload: JSONValue) -> String? {
        guard case .object(let object) = payload, case .object(let message)? = object["message"], case .string(let text)? = message["text_preview"] else {
            return nil
        }
        return text
    }

    // MARK: - Private

    /// The answer of a wait: `found` folded under the client's current grant, or `noGrantLeft` when the grant covers
    /// none of its accounts any more.
    private func answer(
        _ request: EventWaitRequest, positions: [AccountKey: EventPosition], found: [CollectedEvent], tokens: [AccountKey: AccessTokens], skipped: Int64,
        more: Bool
    ) async throws(ToolError) -> EventWaitResult {
        guard let narrowed = await narrow(request, positions: positions, found: found) else {
            return try EventWaitResult(events: [], cursor: EventCursor.seal(positions, tokens: tokens), skippedEvents: skipped, end: .noGrantLeft)
        }
        return try EventWaitResult(
            events: Self.folded(narrowed.found), cursor: EventCursor.seal(narrowed.positions, tokens: tokens), skippedEvents: skipped, more: more)
    }

    /// `request` under its client's current grant (4.6): the accounts the grant still covers, their positions, and the
    /// gathered events of those accounts whose conversation the grant still shows; `nil` when no account is left.
    private func narrow(_ request: EventWaitRequest, positions: [AccountKey: EventPosition], found: [CollectedEvent]) async -> NarrowedWait? {
        var covered: [AccessGrant] = []
        for grant in request.accounts where await visibility.covers(grant.account, for: request.client) {
            covered.append(grant)
        }
        guard !covered.isEmpty else {
            return nil
        }
        let accounts = Set(covered.map(\.account))
        var kept: [CollectedEvent] = []
        for item in found where accounts.contains(item.event.accountKey) {
            if let room = item.event.conversation, !(await visibility.roomVisible(room, to: request.client, on: item.event.accountKey)) {
                continue
            }
            kept.append(item)
        }
        return NarrowedWait(request: request.covering(covered), positions: positions.filter { accounts.contains($0.key) }, found: kept)
    }

    /// Registers a wait within its bounds, or answers `too_many_waits`.
    private func register(_ request: EventWaitRequest) throws(ToolError) -> Int {
        let onConnection = pending.values.count { $0.connection == request.connection }
        let ofClient = pending.values.count { $0.client == request.client }
        guard onConnection < AccessLimits.waitsPerConnection, ofClient < AccessLimits.waitsPerClient, pending.count < AccessLimits.waitsPerProcess else {
            throw .tooManyWaits
        }
        nextWait &+= 1
        pending[nextWait] = PendingWait(client: request.client, connection: request.connection)
        return nextWait
    }

    /// The token sealers of the request's accounts.
    private func tokens(for request: EventWaitRequest) async throws(ToolError) -> [AccountKey: AccessTokens] {
        var tokens: [AccountKey: AccessTokens] = [:]
        for grant in request.accounts {
            tokens[grant.account] = AccessTokens(client: request.client, account: grant.account, keys: try await keys.keys(for: grant.account))
        }
        return tokens
    }

    /// One pass over the request's accounts after `positions`: at most `room` events, the cursor stopping at the last
    /// event returned when the answer is full. Once it is full the pass looks on, without moving the cursor, for one
    /// more event the wait would return (`more`), reading at most one more journal page per account; rows it could not
    /// look at count as more, so `more_available` is never missed, only rarely said of rows that hold nothing for the
    /// wait.
    ///
    /// A position taken before its account's journal was written (no epoch: the account had no grant yet, or the app
    /// had not written its first row) takes the journal's epoch once the journal is written, before the pass reads its
    /// rows, so the cursor the wait seals resumes after them in that journal instead of reading it again from its first
    /// row (8.5); rows pruned before the pass read them are counted as skipped.
    private func collect(
        _ request: EventWaitRequest, expanded: Set<EventKindName>, from positions: [AccountKey: EventPosition], room: Int
    ) async throws(ToolError) -> CollectedPass {
        var positions = positions
        var events: [CollectedEvent] = []
        var more = false
        var skipped: Int64 = 0
        for grant in request.accounts.sorted(by: { $0.account.rawValue < $1.account.rawValue }) {
            guard !more, var position = positions[grant.account] else {
                continue
            }
            if position.epoch == nil {
                let state = try await journal.state(of: grant.account)
                if case .open(let current, _) = state {
                    switch try EventCursor.start(from: position, in: state) {
                    case .after(let seq):
                        position = EventPosition(epoch: current, seq: seq)
                    case .skipped(let seq, let lost):
                        position = EventPosition(epoch: current, seq: seq)
                        skipped &+= lost
                    }
                    positions[grant.account] = position
                }
            }
            let ignoredSenders = await ignored.ignored(on: grant.account)
            var readAfter = position.seq
            var pagesAfterFull = 0
            reading: while true {
                if events.count >= room {
                    guard pagesAfterFull < 1 else {
                        more = true
                        break
                    }
                    pagesAfterFull += 1
                }
                let page = try await journal.arrivals(of: grant.account, after: readAfter, limit: AccessLimits.journalRead)
                for arrival in page.arrivals {
                    readAfter = arrival.seq
                    let event = try await event(of: arrival, for: request, grant: grant, expanded: expanded, ignored: ignoredSenders)
                    guard events.count < room else {
                        if event != nil {
                            more = true
                            break reading
                        }
                        continue
                    }
                    position = EventPosition(epoch: position.epoch, seq: arrival.seq)
                    if let event {
                        events.append(event)
                    }
                }
                if page.arrivals.count < AccessLimits.journalRead {
                    break
                }
            }
            positions[grant.account] = position
        }
        return CollectedPass(events: events, positions: positions, more: more, skipped: skipped)
    }

    /// The event `arrival` gives this request, if any, with its fold: an ignored sender and a room the grant cannot see
    /// are dropped before any kind derives; the user's own events need `include_my_own`.
    private func event(
        of arrival: JournalArrival, for request: EventWaitRequest, grant: AccessGrant, expanded: Set<EventKindName>, ignored: Set<UserId>
    ) async throws(ToolError) -> CollectedEvent? {
        if let sender = arrival.sender, ignored.contains(sender) {
            return nil
        }
        if let room = arrival.room, !(await visibility.roomVisible(room, to: request.client, on: grant.account)) {
            return nil
        }
        if arrival.flags.contains(.fromMe), !request.includeMyOwn {
            return nil
        }
        guard request.keeps(arrival) else {
            return nil
        }
        let claimed = try await derive(arrival, user: grant.user)
        guard let kind = claimed.kind, let payload = claimed.payload, expanded.contains(kind) else {
            return nil
        }
        var link: PermalinkText?
        if let room = arrival.room, let id = arrival.event {
            link = MessageLink.of(id, in: room, via: await reads(arrival.account).linkServers(of: room))
        }
        let event = AccessEvent(
            kind: kind, account: grant.user, accountKey: grant.account, conversation: arrival.room, sender: arrival.sender, at: arrival.at,
            eventID: arrival.event, link: link, revision: arrival.source == .settle ? .decrypted : .placed, payload: payload.payload, seq: arrival.seq)
        return CollectedEvent(event: event, fold: payload.fold)
    }

    /// One result's events with the folding kinds' events folded (8.3): events of one account and kind whose folds give
    /// the same key become the first of them, in its place, its payload counting them. Only events this result carries
    /// fold, and they passed the ignore list and the grant view, so a count never includes a room the client cannot see.
    static func folded(_ collected: [CollectedEvent]) -> [AccessEvent] {
        var counts: [FoldIdentity: Int] = [:]
        for item in collected {
            if let fold = item.fold {
                counts[FoldIdentity(account: item.event.accountKey, kind: item.event.kind, key: fold.key), default: 0] &+= 1
            }
        }
        var placed: Set<FoldIdentity> = []
        var events: [AccessEvent] = []
        for item in collected {
            guard let fold = item.fold else {
                events.append(item.event)
                continue
            }
            let identity = FoldIdentity(account: item.event.accountKey, kind: item.event.kind, key: fold.key)
            guard placed.insert(identity).inserted else {
                continue
            }
            events.append(item.event.withPayload(fold.counted(counts[identity] ?? 1)))
        }
        return events
    }

    /// The kind that claims `arrival` and its payload, derived once per account and sequence.
    private func derive(_ arrival: JournalArrival, user: UserId) async throws(ToolError) -> DerivedArrival {
        if let known = derived[arrival.account]?[arrival.seq] {
            return known
        }
        var result = DerivedArrival(kind: nil, payload: nil)
        for kind in kinds {
            if let payload = try await kind.derive(arrival, reads: reads(arrival.account), account: user) {
                result = DerivedArrival(kind: kind.name, payload: payload)
                break
            }
        }
        var table = derived[arrival.account] ?? [:]
        table[arrival.seq] = result
        if table.count > AccessLimits.journalRead &* 2, let oldest = table.keys.min() {
            table[oldest] = nil
        }
        derived[arrival.account] = table
        return result
    }
}

/// A wait under its client's current grant.
private struct NarrowedWait: Sendable {
    /// The request with only the covered accounts.
    let request: EventWaitRequest
    /// Their positions.
    let positions: [AccountKey: EventPosition]
    /// The gathered events still shown.
    let found: [CollectedEvent]
}

extension EventWaitRequest {
    /// This request over `accounts` only.
    fileprivate func covering(_ accounts: [AccessGrant]) -> EventWaitRequest {
        EventWaitRequest(
            client: client, connection: connection, accounts: accounts, kinds: kinds, includeMyOwn: includeMyOwn, after: after, timeout: timeout,
            conversations: conversations, people: people, maxEvents: maxEvents)
    }
}

/// A pending wait's owner, for the bounds.
private struct PendingWait: Sendable {
    /// The client.
    let client: ClientKey
    /// The connection.
    let connection: Int
}

/// One event a pass found, with how it folds.
struct CollectedEvent: Sendable {
    /// The event as derived.
    let event: AccessEvent
    /// Its fold, or `nil` when its kind never folds.
    let fold: PayloadFold?
}

/// What folded events share: the account, the kind and the kind's key.
private struct FoldIdentity: Sendable, Hashable {
    /// The account.
    let account: AccountKey
    /// The kind.
    let kind: EventKindName
    /// The kind's key.
    let key: EventFoldKey
}

/// What one arrival derived to.
private struct DerivedArrival: Sendable {
    /// The kind that claimed it, `nil` for none.
    let kind: EventKindName?
    /// Its payload.
    let payload: DerivedPayload?
}

/// One pass's events and the positions after it.
private struct CollectedPass: Sendable {
    /// The events, before folding.
    let events: [CollectedEvent]
    /// The positions.
    let positions: [AccountKey: EventPosition]
    /// Whether the pass filled its room and more events of the wait were waiting after it.
    let more: Bool
    /// The rows pruned before the pass read them, of a journal first written after the wait's position was taken.
    let skipped: Int64
}
