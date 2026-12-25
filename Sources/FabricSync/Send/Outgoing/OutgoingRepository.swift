package import FabricCore
package import FabricJSON
package import FabricStore
package import FabricWork

/// The outgoing items presentation renders (DC 12.3, 12.8, 7.7): this process's in-memory submissions, inbox rows
/// not yet imported, and `outgoing` rows, merged by transaction ID so an item keeps one identity from the user's
/// action to its placed event.
///
/// The store's row wins over the inbox row, which wins over the submission. Items render after the room's live
/// end: store rows in queue order (`lane_seq`), then inbox rows in arrival order, then submissions in the order
/// they were made. `failedItems()` backs the global "not sent" list
/// (sending mode 6, R12).
///
/// ```swift
/// let repository = OutgoingRepository(readers: readers, submissions: submissions, inbox: .inbox(writer))
/// let items = try await repository.items(in: room)
/// ```
package struct OutgoingRepository: Sendable {
    /// Store snapshots.
    private let readers: ReaderPool
    /// This process's submissions.
    private let submissions: OutgoingSubmissions
    /// The inbox, when this process reads it.
    private let inbox: OutgoingInboxSource

    /// A repository over `readers`, `submissions` and `inbox`.
    package init(readers: ReaderPool, submissions: OutgoingSubmissions, inbox: OutgoingInboxSource) {
        self.readers = readers
        self.submissions = submissions
        self.inbox = inbox
    }

    /// Every outgoing item of `room`, in display order.
    ///
    /// The submissions are read first, then the inbox, then the store: a submission leaves only after its inbox
    /// commit, and an inbox row only after its import committed, so an item is always in a source read after it
    /// left the previous one.
    package func items(in room: RoomId) async throws(StoreFailure) -> [OutgoingItem] {
        let submitted = submissions.items(in: room).map { OutgoingItem(submitted: $0.command, source: .submitted) }
        let inboxed = try await inboxSends().filter { $0.room == room }
        let (stored, acts) = try await readers.read { snapshot throws(StoreFailure) -> ([OutgoingItem], [HeldAct]) in
            guard case .interned(let nid) = try snapshot.lookup(room) else {
                return ([], [])
            }
            let items = try snapshot.query(OutgoingSQL.byRoom, nid).map { row throws(StoreFailure) in try OutgoingItem(row: row, in: snapshot) }
            return (items, try HeldActs.inRoom(room, in: snapshot))
        }.value
        let storedIDs = Set(stored.map(\.transaction))
        let inboxItems = inboxed.filter { !storedIDs.contains($0.transaction) }
        let known = storedIDs.union(inboxItems.map(\.transaction))
        let held = acts.map { OutgoingItem(held: $0, room: room) }
        let heldAt = acts.filter { $0.wait == .held }.compactMap(\.lanePosition).min()
        let ordered = Self.queuedBehindHeld(stored + inboxItems + submitted.filter { !known.contains($0.transaction) }, actAt: heldAt)
        // What waits behind a message not sent for another reason than the connection (failed, kept unencrypted) says so
        // too; one already behind a held item keeps that word.
        return OutgoingItem.markingWaitsBehindNotSent(ordered) + held
    }

    /// `items` in display order, every item of the room's lane still waiting after one held for want of a connection
    /// marked `behindHeld`: the queue keeps the room's order, so it goes only once the held one is sent or deleted, and
    /// its row says so instead of a wait for the network it may not have.
    static func queuedBehindHeld(_ items: [OutgoingItem], actAt actPosition: Int64? = nil) -> [OutgoingItem] {
        var held = false
        return items.map { item in
            // An act held on the room's lane (an invitation, a setting) is ahead of every send queued after it.
            if let actPosition, item.isQueued, item.laneSequence.map({ $0 > actPosition }) ?? true {
                var behind = item
                behind.queue = .behindHeld(.act)
                return behind
            }
            switch item.kind {
            case .callSignal, .verification:
                return item
            case .message, .media, .reaction, .edit, .redaction, .sticker, .poll, .pollResponse, .pollEnd, .stateChange, .location:
                break
            }
            switch item.queue {
            case .parked(.noConnection):
                held = true
                return item
            case .waiting, .running, .slowedByServer:
                guard held else {
                    return item
                }
                var behind = item
                behind.queue = .behindHeld(.message)
                return behind
            case .parked, .failed, .finished, .behindHeld, .behindNotSent:
                return item
            }
        }
    }

    /// How many of the account's outgoing items, in every room, have not reached the server: messages, edits, files,
    /// reactions and removals still queued, waiting, uploading, sending, held or refused. An item the server took (sent,
    /// waiting only for its placed event) or withdrawn is not counted. The three sources are read as `items(in:)` reads
    /// them and merged by transaction ID, so an item moving between them is counted once. The first message of a new
    /// conversation not made yet (waiting, held for want of a connection, DESIGN 3.12.3, or failed) counts too: it is in
    /// no room's queue until the room exists, and then its row carries the same transaction, so it is counted once.
    /// Sign Out says this count, since signing out discards every such item (H-2).
    package func unsentCount() async throws(StoreFailure) -> Int {
        let submitted = submissions.all().map { OutgoingItem(submitted: $0.command, source: .submitted) }
        let inboxed = try await inboxSends()
        let (stored, firstMessages) = try await readers.read { snapshot throws(StoreFailure) in
            (
                try snapshot.query(OutgoingSQL.all, NoBindings()).map { row throws(StoreFailure) in try OutgoingItem(row: row, in: snapshot) },
                try HeldConversations.unsentFirstMessages(in: snapshot)
            )
        }.value
        var seen = Set<TransactionId>()
        let queued = (stored + inboxed + submitted).filter { seen.insert($0.transaction).inserted && $0.isUnsent }.count
        return queued + firstMessages.filter { seen.insert($0).inserted }.count
    }

    /// Every item that needs the user: blocked or failed rows, and rows whose intent parked or failed. Redactions are not
    /// listed: one that was refused left the room's lane at once and the window's alert reports it (`OutgoingRedactions`,
    /// CR-W14-20).
    package func failedItems() async throws(StoreFailure) -> [OutgoingItem] {
        try await readers.read { snapshot throws(StoreFailure) in
            try snapshot.query(OutgoingSQL.all, NoBindings()).map { row throws(StoreFailure) in try OutgoingItem(row: row, in: snapshot) }
                .filter(\.needsUser)
        }.value
    }

    /// The sends among the inbox rows, readable or not yet imported.
    private func inboxSends() async throws(StoreFailure) -> [OutgoingItem] {
        guard case .inbox(let writer) = inbox else {
            return []
        }
        return try await writer.entries(limit: Self.inboxPage).compactMap { entry in
            guard case .readable(let row) = entry else { return nil }
            let rawKind = row.kind.rawValue
            guard rawKind == SendRoomEventCommand.kind.rawValue || rawKind == ActivityReplyCommand.kind.rawValue,
                let envelope = try? CommandEnvelope.decode(row.envelope) else { return nil }
            let send = if rawKind == ActivityReplyCommand.kind.rawValue {
                (try? ActivityReplyCommand(json: envelope.payload))?.send
            } else {
                try? SendRoomEventCommand(json: envelope.payload)
            }
            return send.map { OutgoingItem(submitted: $0, source: .inbox) }
        }
    }

    /// How many inbox rows one read looks at (the importer's page).
    private static let inboxPage = 256
}

/// Whether a repository reads the inbox.
package enum OutgoingInboxSource: Sendable {
    /// It does not (the agent's notification bodies need only the store).
    case none
    case inbox(InboxWriter)
}

/// One outgoing item as presentation renders it.
package struct OutgoingItem: Sendable, Equatable {
    /// The item's identity for life.
    package let transaction: TransactionId
    package let room: RoomId
    /// What it sends.
    package let kind: OutgoingKind
    /// Its plaintext content.
    package let content: JSONObject
    /// What it relates to.
    package let target: SendTarget
    /// The timeline it is sent into.
    package let thread: SendThread
    /// The send state.
    package let phase: OutgoingPhase
    /// Where its queue mechanics stand.
    package internal(set) var queue: OutgoingQueueState
    /// Which source the item came from.
    package let source: OutgoingSource
    /// Whether Delete can still take it back with nothing reaching the server: an item not imported yet always can.
    package var withdrawal = OutgoingWithdrawal.possible
    /// The held room act this row stands for, nil for a send (`HeldActs`): its conversation shows it as a line.
    package private(set) var heldAct: HeldAct?
    /// Whether an older or another build wrote it (U-A-1): held, it says so instead of the hour without a connection.
    package var writtenInOlderVersion = false
    /// The original time of this send where the queue recorded it.
    package internal(set) var submittedAt: ServerInstant?
    /// Its position in the room's lane, nil for an item not stored yet (behind every stored one).
    private(set) var laneSequence: Int64?

    /// Whether its intent still waits in the queue.
    var isQueued: Bool {
        switch queue {
        case .waiting, .running, .slowedByServer: true
        case .parked, .failed, .finished, .behindHeld, .behindNotSent: false
        }
    }

    /// The row of a held room act: never sent, waiting for the person.
    init(held act: HeldAct, room: RoomId) {
        transaction = act.rowTransaction
        self.room = room
        kind = .stateChange
        content = [:]
        target = .none
        thread = .main
        phase = .queued
        switch act.wait {
        case .held: queue = .parked(.noConnection)
        case .behind(let ahead): queue = .behindHeld(ahead)
        }
        source = .store
        withdrawal = act.reach == .nothingLeft ? .possible : .tooLate
        heldAct = act
    }

    /// The item of a submission or an inbox row: queued.
    init(submitted send: SendRoomEventCommand, source: OutgoingSource) {
        transaction = send.transaction
        room = send.room
        kind = send.kind
        content = send.content
        target = send.target
        thread = send.thread
        phase = .queued
        queue = .waiting
        self.source = source
    }

    /// The item of a submission as a later read finds it: in `phase`, its queue at `queue` (stand-ins of the outgoing
    /// repository, which show an item moving through its phases).
    init(submitted send: SendRoomEventCommand, phase: OutgoingPhase, queue: OutgoingQueueState) {
        transaction = send.transaction
        room = send.room
        kind = send.kind
        content = send.content
        target = send.target
        thread = send.thread
        self.phase = phase
        self.queue = queue
        source = .submitted
    }

    /// The item of a stored row, with its intent's state.
    init(row: OutgoingRow, in snapshot: borrowing ReadTransaction) throws(StoreFailure) {
        let record = try row.record(in: snapshot)
        laneSequence = record.laneSequence
        transaction = record.transaction
        room = record.room
        kind = record.kind
        content = try OutgoingRows.content(of: record, in: snapshot)
        target = record.target
        thread = record.thread
        phase = record.phase
        switch try IntentRecords.header(of: record.intent, in: snapshot) {
        case .noRow:
            queue = .finished
            withdrawal = .tooLate
        case .found(let header):
            let send = try IntentRecords.pendingSend(record.intent, in: snapshot)
            submittedAt = send.since
            queue = OutgoingQueueState(header, lastFailure: send.failure)
            withdrawal = try OutgoingWithdrawal.of(header, in: snapshot)
            if case .parked(.noConnection) = queue {
                writtenInOlderVersion = try IntentRecords.writtenInOlderVersion(record.intent, in: snapshot)
            }
        }
        source = .store
    }

    /// `items`, in their room's queue order, with every item still waiting its turn on the room's lane behind one that
    /// needs the user (a message not sent) marked `behindNotSent`: the room's lane is ordered (C54), so it cannot go
    /// before that one is sent or deleted. Call and verification items keep lanes of their own and are never behind one.
    static func markingWaitsBehindNotSent(_ items: [OutgoingItem]) -> [OutgoingItem] {
        var blocked = false
        return items.map { item in
            guard item.kind != .callSignal, item.kind != .verification else {
                return item
            }
            var marked = item
            switch (item.phase, item.queue) {
            case (.queued, .waiting), (.waiting, .waiting):
                if blocked {
                    marked.queue = .behindNotSent
                }
            default:
                break
            }
            if item.needsUser {
                blocked = true
            }
            return marked
        }
    }

    /// Whether the item has not reached the server: anything but an item the server took or one withdrawn.
    var isUnsent: Bool {
        if case .sent = phase {
            return false
        }
        if case .withdrawn = phase {
            return false
        }
        return true
    }

    /// Whether the user must act on the item as an unsent message: a blocked or failed phase, or an intent that parked or
    /// failed; never a redaction, whose refusal the window reports on the message it targets.
    var needsUser: Bool {
        guard kind != .redaction else {
            return false
        }
        switch (phase, queue) {
        case (.blocked, _), (.failed, _), (_, .parked), (_, .failed): return true
        default: return false
        }
    }
}

/// Where an item's intent stands.
package enum OutgoingQueueState: Sendable, Equatable {
    /// Not imported yet, or waiting for its turn and prerequisites.
    case waiting
    /// Running a step or waiting for its observation.
    case running
    /// Waiting because the server refused its last attempt for its rate limit (429, `M_LIMIT_EXCEEDED`): it goes again
    /// by itself once the wait the server named has passed, so it is on its way, never a failure.
    case slowedByServer
    /// Waiting in its room's queue behind a message that was not sent (failed, held, or kept unencrypted after turning
    /// encryption on failed, DC 9.4, C54): it goes once that message is sent or deleted, never by itself, so its row says
    /// why it waits and where the way out is, never "Sending…".
    case behindNotSent
    /// Parked for the user or for repair, with the reason.
    case parked(ParkReason)
    /// Waiting in the room's queue behind an item held for want of a connection (`OutgoingRepository.items(in:)`): it
    /// goes once that one is sent or deleted.
    case behindHeld(HeldAhead)
    /// Failed for good, with the reason.
    case failed(TerminalReason)
    /// The intent ended; the row waits for its placed event.
    case finished

    /// The state of an intent row whose current step last failed with `lastFailure`, if it failed.
    init(_ header: IntentHeader, lastFailure: FailureClassName?) {
        switch (header.state, header.parkReason, header.terminalReason) {
        case (.parked, .known(let reason), _): self = .parked(reason)
        case (.failed, _, .known(let reason)): self = .failed(reason)
        case (.pending, _, _) where lastFailure == .rateLimited: self = .slowedByServer
        case (.pending, _, _): self = header.attempts > 0 ? .running : .waiting
        case (.awaitingObservation, _, _): self = .running
        case (.succeeded, _, _), (.cancelled, _, _), (.parked, _, _), (.failed, _, _): self = .finished
        }
    }
}

/// Which source an item came from.
package enum OutgoingSource: Sendable, Hashable {
    /// This process's in-memory submission.
    case submitted
    /// An inbox row not yet imported.
    case inbox
    case store
}

/// What an item waiting behind a held one waits for.
package enum HeldAhead: Sendable, Hashable {
    /// A message, reaction, edit or deletion held before it.
    case message
    /// A room act held before it (an invitation, a setting).
    case act
}

extension OutgoingRepository {
    /// The events the store placed `transactions` as, read at one store version (`SentTransactions.events(sentAs:in:)`):
    /// a send the store reconciled with its event left the outgoing rows in that commit, and a timeline keeps its row
    /// until its own read of that version shows the event.
    package func placedEvents(of transactions: Set<TransactionId>) async throws(StoreFailure) -> Versioned<[TransactionId: EventId]> {
        try await readers.read { snapshot throws(StoreFailure) in
            try SentTransactions.events(sentAs: transactions, in: snapshot)
        }
    }
}
