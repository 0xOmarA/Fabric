package import FabricCore
package import FabricE2EE
package import FabricStore
internal import Synchronization

/// Agent access's arrival journal (agent access 8.2, CR-W12-53 (1), (5)): a durable, bounded record in the account store
/// of everything that arrived, on one sequence, so `wait_for_events` and every other route read events from one source
/// and a client that reconnects resumes from its cursor with nothing missed. It records arrivals of every type, so a
/// later event kind is a derive function, never a writer change or a migration.
///
/// | Source | Written by | When |
/// |--------|------------|------|
/// | `room_event`, `own_membership` | the notification ledger's pass (`recordPlaced`) | an event's first placement in its room's main sequence at or above the room's notification horizon, whichever writer placed it (the ledger's own eligibility, PN 1.7.3), never a repair; an own invitation when its candidate is made |
/// | `gap` | the ledger's pass (`recordGap`) | a gap placed at or above the horizon; the ledger also makes the journal's own gap work for a room PN does not fill |
/// | `settle` | the ledger's pass (`recordSettle`) | the transaction that persists a late-decrypted event whose row is still in the journal, once per event |
/// | `to_device` | EI's to-device ingest (`ToDeviceArrivalSink`) | every to-device event outside EI's key-material list, Olm-encrypted or plaintext, with `encrypted` saying which |
/// | `account_data` | `ArrivalProjection` | each account-data document a commit wrote |
///
/// Highlights the ledger cannot decide yet carry `highlightPending`; readers never read past the first such row (the
/// settled watermark, `ArrivalJournalRead`), and the ledger clears it in place when it decides or its grace ends
/// (`settleMention`). Every writer is a no-op unless `recording` says the account has a grant; the first write after it
/// does starts a new epoch, and `ArrivalProjection` deletes every row when it stops. At most 20,000 rows or 14 days of
/// the homeserver's time, pruned in the writing transaction at every 512th sequence, never on a timer.
///
/// ```swift
/// let journal = ArrivalJournal(recording: recording, clock: context.homeserverClock)
/// try journal.recordPlaced(ArrivalPlacement(...), in: &txn)
/// ```
package struct ArrivalJournal: ToDeviceArrivalSink {
    /// The most rows kept: the prune at every `pruneInterval`th sequence keeps 511 fewer, so the journal never holds more.
    package static let rowBound: Int64 = 20_000
    /// How often the writing transaction prunes, in sequences.
    package static let pruneInterval: Int64 = 512
    /// The longest a row is kept, in the homeserver's milliseconds (14 days).
    package static let ageBound: Int64 = 1_209_600_000

    /// Whether the account's journal is written now.
    package let recording: ArrivalRecording
    /// The homeserver's time, for each row's `arrived_ms`.
    private let clock: any HomeserverClock

    /// A journal written while `recording` says so, dating rows with `clock`.
    package init(recording: ArrivalRecording, clock: any HomeserverClock) {
        self.recording = recording
        self.clock = clock
    }

    /// A journal that writes nothing: a composition without agent access, and every test that does not exercise it.
    package static func notRecording() -> ArrivalJournal {
        ArrivalJournal(recording: ArrivalRecording(.off), clock: UnknownServerClock())
    }

    /// Records an event first placed at or above its room's horizon, or an own invitation.
    package func recordPlaced(_ placed: ArrivalPlacement, in txn: inout WriteTransaction) throws(StoreFailure) {
        guard case .recording = recording.current else {
            return
        }
        var flags = placed.flags
        switch placed.mention {
        case .decided(true): flags.insert(.mentionsMe)
        case .decided(false): break
        case .pending: flags.insert(.highlightPending)
        }
        try append(
            ArrivalRow(
                source: placed.ownMembership ? .ownMembership : .roomEvent, type: placed.type, room: placed.room, event: placed.event,
                sender: placed.sender, stateKey: placed.stateKey, settles: nil, flags: flags, arrivedMilliseconds: placed.serverTimestamp),
            in: &txn)
    }

    /// Records a gap placed at or above `room`'s horizon: messages may be missing there until a fill places them.
    package func recordGap(room: RoomNid, in txn: inout WriteTransaction) throws(StoreFailure) {
        guard case .recording = recording.current else {
            return
        }
        try append(
            ArrivalRow(
                source: .gap, type: "", room: room, event: nil, sender: nil, stateKey: nil, settles: nil, flags: ArrivalFlags(),
                arrivedMilliseconds: nil),
            in: &txn)
    }

    /// Whether any row waits for its highlight (one partial-index lookup): the ledger asks once per pass before it settles
    /// candidates' rows in place, so a pass with nothing waiting costs no update per candidate.
    package func holdsPendingMention(in txn: borrowing WriteTransaction) throws(StoreFailure) -> Bool {
        try txn.query(ArrivalScalarQuery.firstPending, NoBindings()).first != nil
    }

    /// Whether the journal already holds a row of `event`: a re-placement of it is never an arrival again.
    package func holdsRow(of event: EventNid, in txn: borrowing WriteTransaction) throws(StoreFailure) -> Bool {
        try txn.query(ArrivalEventQuery.anyRow, event).first != nil
    }

    /// Whether `event` has a row still waiting for its decryption and no settle row yet: the ledger then evaluates the
    /// decrypted event for `recordSettle`.
    package func awaitsSettle(_ event: EventNid, in txn: borrowing WriteTransaction) throws(StoreFailure) -> Bool {
        guard case .recording = recording.current else {
            return false
        }
        return try txn.query(ArrivalPendingQuery.awaitingSettle, event).first != nil
    }

    /// Appends the `settle` row of `event`, decrypted in this transaction, pointing at its pending row, with what is known
    /// now; once per event, and only while the pending row is in the journal.
    package func recordSettle(of event: EventNid, mention: ArrivalMention, in txn: inout WriteTransaction) throws(StoreFailure) {
        guard case .recording = recording.current, let pending = try txn.query(ArrivalPendingQuery.awaitingSettle, event).first else {
            return
        }
        var flags = pending.flags
        flags.remove(.decryptionPending)
        flags.remove(.mentionsMe)
        flags.remove(.highlightPending)
        switch mention {
        case .decided(true): flags.insert(.mentionsMe)
        case .decided(false): break
        case .pending: flags.insert(.highlightPending)
        }
        try append(
            ArrivalRow(
                source: .settle, type: pending.type, room: pending.room, event: event, sender: pending.sender, stateKey: pending.stateKey,
                settles: pending.seq, flags: flags, arrivedMilliseconds: nil),
            in: &txn)
    }

    /// The ledger decided the highlight of `event`, or its grace ended: every row of the event still waiting clears the
    /// flag in place and says whether it mentions the user.
    package func settleMention(of event: EventNid, mentionsMe: Bool, in txn: inout WriteTransaction) throws(StoreFailure) {
        guard case .recording = recording.current else {
            return
        }
        let decided = mentionsMe ? ArrivalFlag.mentionsMe.bit : 0
        try txn.execute(ArrivalMentionSettle.ofEvent, Parameters(decided, event), effect: .bookkeeping)
    }

    /// Records an account-data document written in this transaction: global when `room` is absent.
    func recordAccountData(type: String, room: RoomNid?, in txn: inout WriteTransaction) throws(StoreFailure) {
        guard case .recording = recording.current else {
            return
        }
        try append(
            ArrivalRow(
                source: .accountData, type: type, room: room, event: nil, sender: nil, stateKey: nil, settles: nil, flags: ArrivalFlags(),
                arrivedMilliseconds: nil),
            in: &txn)
    }

    /// Records a to-device event outside EI's key-material list (EI's ingest calls it through `ToDeviceArrivalSink`):
    /// type and sender, with `encrypted` when it arrived Olm-encrypted.
    package func record(type: String, sender: UserId, encryption: ToDeviceArrivalChannel, in txn: inout WriteTransaction) throws(StoreFailure) {
        guard case .recording = recording.current else {
            return
        }
        let flags: ArrivalFlags =
            switch encryption {
            case .olmEncrypted: ArrivalFlags([.encrypted])
            case .plaintext: ArrivalFlags()
            }
        try append(
            ArrivalRow(
                source: .toDevice, type: type, room: nil, event: nil, sender: try txn.intern(sender), stateKey: nil, settles: nil, flags: flags,
                arrivedMilliseconds: nil),
            in: &txn)
    }

    /// Deletes every row and the epoch: the account's last grant went, or agent access was turned off.
    func stop(in txn: inout WriteTransaction) throws(StoreFailure) {
        guard try txn.query(ArrivalEpochQuery.current, NoBindings()).first != nil else {
            return
        }
        try txn.execute(ArrivalReset.deleteRows, NoBindings(), effect: .bookkeeping)
        try txn.execute(ArrivalReset.deleteEpoch, NoBindings(), effect: .bookkeeping)
    }

    /// Appends `row` after starting an epoch when none exists, and prunes at every `pruneInterval`th sequence.
    private func append(_ row: ArrivalRow, in txn: inout WriteTransaction) throws(StoreFailure) {
        try txn.execute(ArrivalEpochStart.ifAbsent, ArrivalEpoch.random().bytes, effect: .bookkeeping)
        let arrived: Int64
        if case .known(let now) = clock.now() {
            arrived = now.milliseconds
        } else if let stated = row.arrivedMilliseconds {
            arrived = stated
        } else {
            arrived = try txn.query(ArrivalScalarQuery.newestArrival, NoBindings()).first ?? 0
        }
        try txn.execute(
            ArrivalInsert.row,
            Parameters(
                row.source, row.type, row.room?.value, row.event?.value, row.sender?.value, row.stateKey, row.settles, row.flags.rawValue, arrived),
            effect: .bookkeeping)
        guard let seq = try txn.query(ArrivalScalarQuery.newestSeq, NoBindings()).first, seq.isMultiple(of: Self.pruneInterval) else {
            return
        }
        try txn.execute(ArrivalPrune.upToSeq, seq &- (Self.rowBound &- Self.pruneInterval &+ 1), effect: .bookkeeping)
        try txn.execute(ArrivalPrune.olderThan, Self.ageBound, effect: .bookkeeping)
        try txn.execute(ArrivalReset.moveOldest, NoBindings(), effect: .bookkeeping)
    }
}

/// Whether an account's journal is written (agent access 8.2): while agent access is on and the registry's
/// `agent_access` module holds at least one grant row for the account. The owner reads it through `AgentGrantPresence`
/// at acquisition and on every `agentAccessChanged` and sets it here; the writers read it in memory, so an account
/// without a grant pays nothing per sync (AA-B1).
package final class ArrivalRecording: Sendable {
    /// The current state.
    private let state: Mutex<ArrivalRecordingState>

    /// A switch starting at `initial`.
    package init(_ initial: ArrivalRecordingState) {
        state = Mutex(initial)
    }

    /// Whether the journal is written now.
    package var current: ArrivalRecordingState {
        state.withLock { $0 }
    }

    /// Sets the state, as the owner reads grant presence.
    package func set(_ new: ArrivalRecordingState) {
        state.withLock { $0 = new }
    }
}

/// Whether an account's journal is written.
package enum ArrivalRecordingState: Sendable, Hashable {
    /// The account has a grant: every arrival is recorded.
    case recording
    /// No grant, or agent access is off: nothing is recorded, and an existing journal is deleted.
    case off
}

/// Whether an account has a grant row (agent access 4.3, 8.2): agent access's registry module, read by the owner (W12.7d
/// implements it over its stores; a forged row can only switch the journal on, which grants nothing).
package protocol AgentGrantPresence: Sendable {
    /// Whether agent access is on and at least one grant row names `account`.
    func journal(for account: AccountKey) async -> ArrivalRecordingState
}

/// No grant store: no journal is written (the composition before agent access's grants exist).
package struct NoAgentGrants: AgentGrantPresence {
    /// Nothing.
    package init() {}

    /// Never recording.
    package func journal(for account: AccountKey) async -> ArrivalRecordingState {
        .off
    }
}

/// One placement the ledger records.
package struct ArrivalPlacement: Sendable {
    /// The room.
    package let room: RoomNid
    /// The event; absent for an invitation known only from stripped state.
    package let event: EventNid?
    /// The event type.
    package let type: String
    /// The sender.
    package let sender: UserNid?
    /// The state key of a state event.
    package let stateKey: String?
    /// Whether it changes the user's own membership (an invitation, join, leave, kick or ban).
    package let ownMembership: Bool
    /// The flags known at placement (`fromMe`, `direct`, `firstContact`, `decryptionPending`).
    package let flags: ArrivalFlags
    /// Whether it mentions the user, as the ledger's push evaluation says.
    package let mention: ArrivalMention
    /// The server's timestamp of the event, used only while the homeserver's time is unknown.
    package let serverTimestamp: Int64?

    /// A placement from its parts.
    package init(
        room: RoomNid, event: EventNid?, type: String, sender: UserNid?, stateKey: String?, ownMembership: Bool, flags: ArrivalFlags,
        mention: ArrivalMention, serverTimestamp: Int64?
    ) {
        self.room = room
        self.event = event
        self.type = type
        self.sender = sender
        self.stateKey = stateKey
        self.ownMembership = ownMembership
        self.flags = flags
        self.mention = mention
        self.serverTimestamp = serverTimestamp
    }
}

/// Whether an arrival mentions the user (agent access 8.2 "Settling" rule 1).
package enum ArrivalMention: Sendable, Hashable {
    /// The ledger's push evaluation decided: the highlight or not.
    case decided(Bool)
    /// The evaluation waits for context; the row holds the settled watermark until the ledger decides.
    case pending
}

/// Where an arrival came from (`access_arrival.source`).
package enum ArrivalSource: Int64, PersistedCode, CaseIterable, Sendable {
    /// A timeline or state event of any type.
    case roomEvent = 1
    /// A change of the user's own membership.
    case ownMembership = 2
    /// What a late decryption or a late decision made known about an earlier row.
    case settle = 3
    /// A gap placed after the horizon.
    case gap = 4
    /// A to-device event outside EI's key-material list.
    case toDevice = 5
    /// An account-data document.
    case accountData = 6
}

/// One fact of an arrival (`access_arrival.flags`, one bit each).
package enum ArrivalFlag: Int64, CaseIterable, Sendable {
    /// The ledger's push evaluation highlights it.
    case mentionsMe = 0
    /// The user sent it.
    case fromMe = 1
    /// Its room is a direct chat.
    case direct = 2
    /// An invitation marked direct from a person with no existing direct chat.
    case firstContact = 3
    /// Its decryption waits for a key.
    case decryptionPending = 4
    /// The highlight is not decided yet.
    case highlightPending = 5
    /// A to-device event that arrived Olm-encrypted.
    case encrypted = 6

    /// The flag's bit.
    package var bit: Int64 {
        Int64(1) << rawValue
    }
}

/// The facts of one arrival.
package struct ArrivalFlags: Sendable, Hashable {
    /// The bits.
    package private(set) var rawValue: Int64

    /// No facts.
    package init() {
        rawValue = 0
    }

    /// The facts `flags` name.
    package init(_ flags: [ArrivalFlag]) {
        rawValue = flags.reduce(0) { $0 | $1.bit }
    }

    /// The facts stored as `rawValue`; bits this build does not know are kept.
    package init(rawValue: Int64) {
        self.rawValue = rawValue
    }

    /// Whether `flag` holds.
    package func contains(_ flag: ArrivalFlag) -> Bool {
        rawValue & flag.bit != 0
    }

    /// Sets `flag`.
    package mutating func insert(_ flag: ArrivalFlag) {
        rawValue |= flag.bit
    }

    /// Clears `flag`.
    package mutating func remove(_ flag: ArrivalFlag) {
        rawValue &= ~flag.bit
    }
}

/// A journal epoch (agent access 8.2): 16 random bytes, replaced when the journal restarts; a cursor of another epoch is
/// `cursor_expired`.
package struct ArrivalEpoch: Sendable, Hashable {
    /// The bytes.
    package let bytes: [UInt8]

    /// An epoch of `bytes`.
    package init(bytes: [UInt8]) {
        self.bytes = bytes
    }

    /// A new random epoch.
    static func random() -> ArrivalEpoch {
        var generator = SystemRandomNumberGenerator()
        return ArrivalEpoch(bytes: (0..<16).map { _ in UInt8.random(in: .min ... .max, using: &generator) })
    }
}

/// A row to append.
struct ArrivalRow {
    /// Its source.
    let source: ArrivalSource
    /// Its type.
    let type: String
    /// Its room.
    let room: RoomNid?
    /// Its event.
    let event: EventNid?
    /// Its sender.
    let sender: UserNid?
    /// Its state key.
    let stateKey: String?
    /// The row it settles.
    let settles: Int64?
    /// Its flags.
    let flags: ArrivalFlags
    /// A time it states, used only while the homeserver's is unknown.
    let arrivedMilliseconds: Int64?
}

/// A clock that never knows the homeserver's time.
private struct UnknownServerClock: HomeserverClock {
    /// Always unknown.
    func now() -> Knowledge<ServerInstant> {
        .unknown(.notReportedByServer)
    }
}
