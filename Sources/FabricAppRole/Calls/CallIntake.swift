package import FabricCore
internal import FabricJSON
package import FabricNotify
internal import FabricRuntime
package import FabricStore
package import FabricVoIP
internal import os

/// Feeds an account's call sessions (ES 1.6.4, UI role only): every call event the store receives from a sync after the
/// intake started goes to the account's `CallSessionRegistry` as it commits, decrypted ones once their key arrived, and
/// every departure of a member goes to it as `memberLeft`.
///
/// The intake reads the account's UI reader pool on each commit its change feed carries (the relay keeps the feed
/// moving whoever owns the store), so a call event the agent's sync stored reaches the registry exactly like one this
/// process stored. It walks the `event` table by `event_nid` past the last event it read, keeping only events of a live
/// or catch-up sync, so history reached by pagination or context never reaches a session. An encrypted event without
/// its key yet is looked at again on later commits for as long as an invite could still be answered (`decryptionWait`);
/// once its key arrived its call signal goes to the registry with its age at receipt and, apart from it, the time it
/// waited, which the registry subtracts from the ring as the system ring does (`InviteLiveness`). Each signal carries
/// the room's join rule, read in the same read transaction, so an invite in a public room is not presented in-app
/// either (spec "Invitees", PN 1.9).
///
/// An invite goes to the registry only while `admission` answers `answerable` for its room: the account's calls ask
/// whether the account is offered calls (ES 1.4.7), since a presented invite offers Answer and Decline, which send
/// `m.call.*` events a guest on a server before v1.2 may not send. An invite refused there never reaches a session, so
/// no ring mirror, call window or Join shows it; the room's timeline still does.
///
/// ```swift
/// let intake = CallIntake(readers: readers, feed: feed, registry: registry, turn: turn, time: time, start: await CallIntake.start(of: readers))
/// group.addTask { await intake.run() }
/// ```
nonisolated package struct CallIntake: Sendable {
    /// How long an encrypted event waits for its key before the intake stops looking at it: an invite's lifetime.
    package static let decryptionWait = Duration.seconds(90)
    /// The most events one read takes.
    static let batch = 200
    /// How long the intake waits before reading again after a read failed, doubled at each further failure up to
    /// `retryPauseLimit`: a failed read is not followed by a commit of its own, and an invite it missed must still ring.
    static let retryPause = Duration.seconds(1)
    /// The longest pause between reads that keep failing.
    static let retryPauseLimit = Duration.seconds(8)

    /// The account's reader pool.
    private let readers: ReaderPool
    /// The account's UI feed.
    private let feed: ChangeFeed
    /// The account's call sessions.
    private let registry: CallSessionRegistry
    /// The account's TURN cache, told of each ring so answering finds fresh credentials.
    private let turn: TurnCredentialCache?
    /// The clock of the decryption wait.
    private let time: TimeSource
    /// Where the intake starts.
    private let start: CallIntakeStart
    /// Whether an invite in a room is presented (asked for each invite as it is delivered).
    private let admission: CallInviteAdmission

    /// An intake reading `readers` at the commits of `feed` into `registry` from `start` on, telling `turn` of rings,
    /// presenting the invites `admission` admits (every invite unless it says otherwise).
    package init(
        readers: ReaderPool, feed: ChangeFeed, registry: CallSessionRegistry, turn: TurnCredentialCache?, time: TimeSource, start: CallIntakeStart,
        admission: @escaping CallInviteAdmission = { _ in .answerable }
    ) {
        self.readers = readers
        self.feed = feed
        self.registry = registry
        self.turn = turn
        self.time = time
        self.start = start
        self.admission = admission
    }

    /// Where an intake of `readers` starts when the account's calls are built: after the newest event stored then, so an
    /// event the store receives between then and `run()` (the agent syncing while the app launches) is still delivered.
    package static func start(of readers: ReaderPool) async -> CallIntakeStart {
        do {
            return try await readers.read { snapshot throws(StoreFailure) -> CallIntakeStart in
                guard let newest = try snapshot.query(NewestEventQuery.all, NoBindings()).first else {
                    return .beforeEverything
                }
                return .after(newest)
            }.value
        } catch {
            Log.voip.error("the call intake could not read where to start: \(cases: error)")
            return .beforeEverything
        }
    }

    /// Follows the store from the start until the calling task is cancelled. A read that fails is tried again after a
    /// pause (`retryPause`, growing to `retryPauseLimit`), whether or not another commit comes meanwhile.
    package func run() async {
        let subscription = feed.subscribeToEveryCommit()
        let clock = OpenedClock.continuous(of: time)
        var cursor = start
        var waiting: [WaitingEvent] = []
        var pause = Self.retryPause
        var wakeups = subscription.wakeups.makeAsyncIterator()
        while !Task.isCancelled {
            _ = subscription.drain()
            guard let read = await self.read(after: cursor, waiting: waiting) else {
                do {
                    try await clock.sleep(for: pause)
                } catch {
                    return
                }
                pause = min(pause * 2, Self.retryPauseLimit)
                continue
            }
            pause = Self.retryPause
            cursor = read.cursor
            waiting = read.waiting
            for item in read.items {
                await deliver(item)
            }
            if read.more {
                continue
            }
            guard await wakeups.next() != nil else {
                return
            }
        }
    }

    /// The invite of `call` while the store records the call as only invited (not answered, rejected or hung up), with
    /// its age at receipt; an invite that arrived before the intake started is answered from a notification this way.
    package func invite(of call: CallKey) async -> StoredInvite {
        do {
            return try await readers.read { snapshot throws(StoreFailure) -> StoredInvite in
                guard case .interned(let room) = try snapshot.lookup(call.room),
                    let event = try snapshot.query(InvitedCallQuery.byCall, Parameters(room, call.call.rawValue)).first,
                    let row = try snapshot.query(CallEventByIDQuery.byEvent, event).first
                else {
                    return .none
                }
                switch try Self.item(of: row, in: snapshot, plaintext: DecryptedCallPlaintext()) {
                case .item(.signal(let signal, _, let age, _, let joinRule)) where signal.call == call.call:
                    return .signal(signal, age: age, joinRule: joinRule)
                case .item, .waitForKey, .nothing:
                    return .none
                }
            }.value
        } catch {
            Log.voip.error("a call's invite could not be read: \(cases: error)")
            return .unreadable
        }
    }

    /// Whether an invite arriving in `room` now would be presented: the answer of the intake's `admission`, which reports
    /// a refusal as it would for a real invite.
    package func admits(inviteIn room: RoomId) async -> IncomingCallAvailability {
        await admission(room)
    }

    /// Starts fetching the TURN credentials for an invite about to be presented outside the intake (a ring still open at
    /// launch, `LaunchRings`), as the intake does for the invites it presents; returns at once.
    package func ringArrived() async {
        await turn?.ringArrived()
    }

    /// Hands one item to the registry; an invite only when `admission` admits it. Telling the TURN cache of the ring only
    /// starts its fetch, so nothing after the invite waits for the credentials.
    private func deliver(_ item: IntakeItem) async {
        switch item {
        case .signal(let signal, let room, let age, let sinceReceipt, let joinRule):
            if case .invite = signal.kind {
                guard await admits(inviteIn: room) == .answerable else {
                    return
                }
                await turn?.ringArrived()
            }
            await registry.receive(signal, in: room, age: age, sinceReceipt: sinceReceipt, joinRule: joinRule)
        case .departure(let user, let room):
            await registry.memberLeft(user, in: room)
        }
    }

    /// The items of the events after `cursor` and of the waiting encrypted events whose key arrived; nil when the store
    /// could not be read.
    private func read(after cursor: CallIntakeStart, waiting: [WaitingEvent]) async -> IntakeRead? {
        let now = time.continuousNow
        do {
            return try await readers.read { snapshot throws(StoreFailure) -> IntakeRead in
                let plaintext = DecryptedCallPlaintext()
                var items: [IntakeItem] = []
                var stillWaiting: [WaitingEvent] = []
                for entry in waiting {
                    switch try Self.decrypted(entry.event, in: snapshot, plaintext: plaintext) {
                    case .signal(let signal, _, _) where try Self.silentInvite(signal, entry.event, catchUp: entry.catchUp, in: snapshot):
                        break
                    case .signal(let signal, let room, let joinRule):
                        items.append(
                            .signal(signal, room: room, age: entry.age, sinceReceipt: now - entry.seen, joinRule: joinRule))
                    case .notACall:
                        break
                    case .notYet where now - entry.seen < Self.decryptionWait:
                        stillWaiting.append(entry)
                    case .notYet:
                        break
                    }
                }
                let rows = try snapshot.query(LiveCallCandidatesQuery.after, Parameters(cursor.value, Int64(Self.batch)))
                for row in rows {
                    switch try Self.item(of: row, in: snapshot, plaintext: plaintext) {
                    case .item(let item): items.append(item)
                    case .waitForKey(let reported):
                        stillWaiting.append(WaitingEvent(event: row.event, reported: reported, catchUp: row.catchUp, seen: now))
                    case .nothing: break
                    }
                }
                let next = rows.last.map { CallIntakeStart.after($0.event) } ?? cursor
                return IntakeRead(items: items, waiting: stillWaiting, cursor: next, more: rows.count == Self.batch)
            }.value
        } catch {
            Log.voip.error("the call intake could not read new events: \(cases: error)")
            return nil
        }
    }

    /// What one new event contributes.
    private static func item(of row: CallCandidateRow, in snapshot: borrowing ReadTransaction, plaintext: DecryptedCallPlaintext)
        throws(StoreFailure) -> RowOutcome
    {
        guard case .interned(let room) = try snapshot.identifier(of: row.room), case .interned(let sender) = try snapshot.identifier(of: row.sender),
            let document = try? JSONDocument.parse(row.raw)
        else {
            return .nothing
        }
        let reported = document.root[JSONKey("unsigned")].flatMap { (try? $0.decodeIfPresent(Int64.self, at: "age"))?.map(WireNumber.integer) }
        switch row.type {
        case "m.room.member":
            guard let target = row.stateKey.flatMap({ try? UserId($0) }),
                let membership = document.root[JSONKey("content")].flatMap({ try? $0.decode(String.self, at: "membership") }),
                membership == "leave" || membership == "ban"
            else {
                return .nothing
            }
            return .item(.departure(target, room: room))
        case "m.room.encrypted":
            switch try decrypted(row.event, in: snapshot, plaintext: plaintext) {
            case .signal(let signal, _, _) where try silentInvite(signal, row.event, catchUp: row.catchUp, in: snapshot):
                return .nothing
            case .signal(let signal, _, let joinRule):
                return .item(
                    .signal(
                        signal, room: room, age: EventAge.atReceipt(reportedMilliseconds: reported, window: .unobserved),
                        sinceReceipt: .zero, joinRule: joinRule))
            case .notACall:
                return .nothing
            case .notYet:
                return .waitForKey(reported)
            }
        default:
            guard let content = document.root[JSONKey("content")],
                case .signal(let signal) = CallSignal.decode(type: row.type, content: content, sender: sender),
                try !silentInvite(signal, row.event, catchUp: row.catchUp, in: snapshot)
            else {
                return .nothing
            }
            return .item(
                .signal(
                    signal, room: room, age: EventAge.atReceipt(reportedMilliseconds: reported, window: .unobserved),
                    sinceReceipt: .zero, joinRule: try joinRule(of: row.room, in: snapshot)))
        }
    }

    /// Whether `signal`, of `event`, is an invite the system ring left silent, which the in-app ring then leaves silent
    /// too (PN 1.9): one that arrived in a catch-up sync (a Mac waking hours after the call), or one whose ring the
    /// notification ledger recorded as suppressed in the transaction that stored or decrypted it (the push rules silent
    /// for it, as in a muted room or from an ignored sender; a public room; another invitee). Other signals of its call
    /// still go to the registry, which ignores those of a call it does not hold.
    private static func silentInvite(_ signal: CallSignal, _ event: EventNid, catchUp: Bool, in snapshot: borrowing ReadTransaction)
        throws(StoreFailure) -> Bool
    {
        guard case .invite = signal.kind else {
            return false
        }
        if catchUp {
            return true
        }
        return try IgnoredRings.reason(of: event, in: snapshot) != nil
    }

    /// The room's join rule as the ring rules read it (`m.room.join_rules` `join_rule`, as PN's ledger reads it): an
    /// absent or invalid event is not public.
    private static func joinRule(of room: RoomNid, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> InviteJoinRule {
        guard let row = try snapshot.query(JoinRuleQuery.ofRoom, room).first, row.validity == .valid,
            let document = try? JSONDocument.parse(row.raw),
            let rule = try? document.root.member("content").member("join_rule").string()
        else {
            return .notPublic
        }
        return rule == "public" ? .public : .notPublic
    }

    /// The call signal of an encrypted event, once decrypted.
    private static func decrypted(_ event: EventNid, in snapshot: borrowing ReadTransaction, plaintext: DecryptedCallPlaintext)
        throws(StoreFailure) -> DecryptedOutcome
    {
        guard case .decrypted(let payload) = try plaintext.plaintext(of: event, in: snapshot) else {
            return .notYet
        }
        guard CallSignal.isCallType(payload.type), let row = try snapshot.query(CallEventEnvelopeQuery.byEvent, event).first,
            case .interned(let room) = try snapshot.identifier(of: row.room), case .interned(let sender) = try snapshot.identifier(of: row.sender),
            let content = try? payload.content.document(),
            case .signal(let signal) = CallSignal.decode(type: payload.type, content: content.root, sender: sender)
        else {
            return .notACall
        }
        return .signal(signal, room: room, joinRule: try joinRule(of: row.room, in: snapshot))
    }
}

/// A call's invite as the store holds it.
nonisolated package enum StoredInvite: Sendable {
    /// The invite with its age at receipt and its room's join rule.
    case signal(CallSignal, age: Knowledge<EventAge>, joinRule: InviteJoinRule)
    /// The call is unknown, settled, or its invite cannot be read as one.
    case none
    /// The store could not be read: nothing is known about the call.
    case unreadable
}

/// Where an intake stands in the `event` table.
nonisolated package enum CallIntakeStart: Sendable, Equatable {
    /// No event was stored when it started.
    case beforeEverything
    /// After this event.
    case after(EventNid)

    /// Whether `event` was stored when the intake started, so the intake never reads it.
    func precedes(_ event: EventNid) -> Bool {
        event.value <= value
    }

    /// The bound of the next read.
    fileprivate var value: Int64 {
        switch self {
        case .beforeEverything: 0
        case .after(let event): event.value
        }
    }
}

/// Whether the account's calls present an invite that arrived in a room: `answerable` hands it to the registry,
/// `notOffered` drops it (ES 1.4.7). Asked on the main actor, where the account's capabilities live.
package typealias CallInviteAdmission = @MainActor @Sendable (RoomId) -> IncomingCallAvailability

/// One thing for the registry.
nonisolated private enum IntakeItem: Sendable {
    /// A call signal of a room with its age at receipt, the time since receipt (the wait for its key) and the room's
    /// join rule.
    case signal(CallSignal, room: RoomId, age: Knowledge<EventAge>, sinceReceipt: Duration, joinRule: InviteJoinRule)
    /// A member left or was banned from a room.
    case departure(UserId, room: RoomId)
}

/// An encrypted event waiting for its key.
nonisolated private struct WaitingEvent: Sendable {
    /// The event.
    let event: EventNid
    /// The server's `unsigned.age` at receipt.
    let reported: Int64?
    /// Whether it arrived in a catch-up sync.
    let catchUp: Bool
    /// When the intake first read it.
    let seen: ContinuousClock.Instant

    /// The event's age at receipt; the time it waited for its key travels apart from it, so an unreported age keeps
    /// the wait.
    var age: Knowledge<EventAge> {
        EventAge.atReceipt(reportedMilliseconds: reported, window: .unobserved)
    }
}

/// One read of the intake.
nonisolated private struct IntakeRead: Sendable {
    /// The items, in store order.
    let items: [IntakeItem]
    /// The encrypted events still waiting.
    let waiting: [WaitingEvent]
    /// Where the next read starts.
    let cursor: CallIntakeStart
    /// Whether the read was cut at its batch size.
    let more: Bool
}

/// What a new event row contributes.
nonisolated private enum RowOutcome: Sendable {
    /// This item.
    case item(IntakeItem)
    /// An encrypted event whose key has not arrived; its reported age.
    case waitForKey(Int64?)
    /// Nothing.
    case nothing
}

/// What an encrypted event's decryption shows.
nonisolated private enum DecryptedOutcome: Sendable {
    /// A call signal of this room, with the room's join rule.
    case signal(CallSignal, room: RoomId, joinRule: InviteJoinRule)
    /// Not a call event.
    case notACall
    /// Not decrypted yet.
    case notYet
}

/// The newest event of the store.
nonisolated private enum NewestEventQuery: StoreQuery {
    /// The query.
    case all

    /// No parameters.
    typealias Bindings = NoBindings
    /// The event.
    typealias Row = EventNid

    /// The SQL (the primary key's last row).
    var sql: StaticString { "SELECT event_nid FROM event ORDER BY event_nid DESC LIMIT 1" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// The events after an event that can matter to a call: call events, encrypted events and member events, of a live or
/// catch-up sync.
nonisolated private enum LiveCallCandidatesQuery: StoreQuery {
    /// After an event.
    case after

    /// The event bound and the limit.
    typealias Bindings = Parameters<Int64, Int64>
    /// One event.
    typealias Row = CallCandidateRow

    /// Seek the partial index `event_live_call` by event number. Keep its predicate and this query in sync.
    var sql: StaticString {
        """
        SELECT event_nid, room_nid, sender_nid, type, state_key, raw, first_arrival FROM event
        WHERE event_nid > ?1 AND first_arrival IN (1, 2)
          AND ((type >= 'm.call.' AND type < 'm.call/') OR type = 'm.room.encrypted' OR type = 'm.room.member')
        ORDER BY event_nid LIMIT ?2
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// The invite event of a call the projection records as only invited (`CallRecordPhase` 1).
nonisolated private enum InvitedCallQuery: StoreQuery {
    /// By room and call ID.
    case byCall

    /// The room and the call ID.
    typealias Bindings = Parameters<RoomNid, String>
    /// The invite event.
    typealias Row = EventNid

    /// The SQL; the primary key of `call`.
    var sql: StaticString { "SELECT invite_event_nid FROM call WHERE room_nid = ?1 AND call_id = ?2 AND phase = 1" }
    /// `voip`.
    var module: SchemaModuleID { SchemaModuleID("voip") }
}

/// One event as the intake reads it, by its integer.
nonisolated private enum CallEventByIDQuery: StoreQuery {
    /// By event.
    case byEvent

    /// The event.
    typealias Bindings = EventNid
    /// The event.
    typealias Row = CallCandidateRow

    /// The SQL.
    var sql: StaticString { "SELECT event_nid, room_nid, sender_nid, type, state_key, raw, first_arrival FROM event WHERE event_nid = ?1" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// A room's current `m.room.join_rules` event, as PN's ledger reads it (`StateEventRawQuery`).
nonisolated private enum JoinRuleQuery: StoreQuery {
    /// Of a room.
    case ofRoom

    /// The room.
    typealias Bindings = RoomNid
    /// The event's bytes and validity.
    typealias Row = JoinRuleRow

    /// The SQL; served by `room_state`'s primary key and `event`'s.
    var sql: StaticString {
        """
        SELECT e.raw, s.validity FROM room_state AS s JOIN event AS e ON e.event_nid = s.event_nid
        WHERE s.room_nid = ?1 AND s.type = 'm.room.join_rules' AND s.state_key = ''
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// A join rules event as the intake reads it.
nonisolated private struct JoinRuleRow: SQLRowDecodable, Sendable {
    /// Its stored bytes.
    let raw: [UInt8]
    /// Whether DC treats its content as valid.
    let validity: StateContentValidity

    /// Decodes `raw, validity`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        raw = try row.blob(0)
        validity = try row.code(StateContentValidity.self, 1)
    }
}

/// The room and sender of one event.
nonisolated private enum CallEventEnvelopeQuery: StoreQuery {
    /// By event.
    case byEvent

    /// The event.
    typealias Bindings = EventNid
    /// The room and sender.
    typealias Row = CallEnvelopeRow

    /// The SQL.
    var sql: StaticString { "SELECT room_nid, sender_nid FROM event WHERE event_nid = ?1" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// One event the intake looks at.
nonisolated private struct CallCandidateRow: SQLRowDecodable, Sendable {
    /// The event.
    let event: EventNid
    /// Its room.
    let room: RoomNid
    /// Its sender.
    let sender: UserNid
    /// Its type.
    let type: String
    /// Its state key, for state events.
    let stateKey: String?
    /// Its stored bytes.
    let raw: [UInt8]
    /// Whether it arrived in a catch-up sync (`first_arrival` 2) rather than a live one (1).
    let catchUp: Bool

    /// Decodes `event_nid, room_nid, sender_nid, type, state_key, raw, first_arrival`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        event = try StoredNid.read(row, 0)
        room = try StoredNid.read(row, 1)
        sender = try StoredNid.read(row, 2)
        type = try row.text(3)
        stateKey = try row.optionalText(4)
        raw = try row.blob(5)
        catchUp = try row.int64(6) == 2
    }
}

/// The room and sender of one event.
nonisolated private struct CallEnvelopeRow: SQLRowDecodable, Sendable {
    /// The room.
    let room: RoomNid
    /// The sender.
    let sender: UserNid

    /// Decodes `room_nid, sender_nid`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        room = try StoredNid.read(row, 0)
        sender = try StoredNid.read(row, 1)
    }
}

/// Reads stored integers as interned identifiers.
nonisolated enum StoredNid {
    /// Column `column` of `row` as an interned identifier; a non-positive value is a corrupt row.
    static func read<Kind: InternedKind>(_ row: borrowing RowCursor, _ column: Int32) throws(StoreFailure) -> InternedID<Kind> {
        let value = try row.int64(column)
        do {
            return try InternedID<Kind>(value)
        } catch {
            throw row.failure(column, .outOfRange)
        }
    }
}
