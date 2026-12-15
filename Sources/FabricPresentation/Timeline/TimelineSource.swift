package import FabricCore
package import FabricE2EE
internal import FabricJSON
package import FabricNotify
internal import FabricProtocol
package import FabricStore
package import FabricSync
internal import Synchronization

/// What one snapshot of a timeline holds before the builder turns it into items (DC 7.8, 8; ES 1.8.5): the window's
/// rows oldest first, its live end, and each event's edit, decryption, reactions, thread summary and sender name,
/// all read in that one snapshot.
nonisolated package struct TimelinePage: Sendable {
    /// The rows, oldest first, including any overlap retained by an explicit continuation.
    package let rows: [SourceRow]
    /// A file listing can skip plain messages between its cursors. They still count toward the scan budget.
    var omittedMessages = 0
    package var scannedRows: Int { rows.count + omittedMessages }
    /// Whether the newest row is the live end.
    package let liveEdge: LiveEdgeState
    /// Where the read-marker line is in the main timeline (absent in a thread): the room's `m.fully_read`, or the read
    /// position when no marker is resolved (`ReadMarkerLine`).
    package let readPosition: ReadMarkerSource
    /// The window's room.
    package let room: RoomId
    /// Whether the room is the server-notices room, read in the same snapshot as the rows (DC 9.9).
    package let serverNotices: ServerNoticeRoom
    /// The event a window around an event centres, when it is placed: the anchor's event, or the original when the
    /// anchor is an edit (DC 7.5); `nil` for every other anchor.
    package let focused: EventId?
    /// The account's own name in the room, read with the rows, which its echoes' name rows show (DESIGN C40).
    package var ownName: MemberNameLookup = .notNamed
    /// The account's own picture in the room, read with the rows, which its echoes' avatars show (C28).
    package var ownAvatar: MxcUri? = nil
    /// Whether the room is a direct conversation, read from its summary in the same snapshot: a direct one's setup
    /// shows nothing of its own, as Slack's DMs open on the intro alone (`TimelineBuilder`).
    package var directness: Directness = .notDirect
    /// The names of the people the page's messages mention, read with the rows by the reader their senders are named
    /// by, which the pills naming them show (`MentionedPeople`); a person this Mac knows nothing of is not in it.
    package var mentionedNames: [UserId: UserText] = [:]
    /// The rooms behind the aliases the page's messages link to, which those pills name (`MentionedRooms`).
    package var mentionedRooms: [RoomAlias: RoomId] = [:]
    /// The people the page's messages mention of whom the store holds nothing, whom the timeline asks the loader for.
    package var unknownMentioned: [UserId] = []
    /// Whether a thread page holds the thread's newest rows: false once the card moved back from them
    /// (`TimelineAnchor.threadBefore`, `threadAfter`); a main page says where it stands by its live edge.
    package var holdsThreadNewest = true
    /// Whether the store holds a row of the window's sequence before its first row (a main page; a thread page says
    /// true and counts by its rows).
    package var storedBefore = true
    /// Whether the store holds a row of the window's sequence after its last row (a main page).
    package var storedAfter = true
    /// The newest rows of the main sequence when the window does not reach them, newest last, at most
    /// `TimelineSnapshot.newestBeyondRows`: the messages that arrive while the reader reads older history, which the
    /// list counts for its new-messages pill without moving the window.
    package var newestBeyond: [SourceRow] = []

    /// A thread page's root, read as a main-timeline row reads it (its reactions, reply count and repliers, edit,
    /// redaction and decryption), so the thread card's root follows the store (DESIGN.md C54); nil in the main timeline
    /// and when the store does not hold the root in the room or the account blocked its sender.
    package var threadRoot: SourceEvent? = nil
    /// Replies already stored through sync or history, before they have slots in the thread's own order.
    package var storedThreadReplies: [SourceEvent] = []
    /// Our newest reply when the summary already counts it but it has no position in this thread yet.
    var countedSend: SourceEvent?
    /// Where the New line and the bar over the transcript say the unread messages start, as the window holds it
    /// (`UnreadHold`); nothing in a thread.
    package var unreadStart: UnreadStartPosition = .nothingUnread
    /// Whether the store counts anything of the main timeline unread now, whatever the window holds.
    package var anythingUnread = false
    /// What the cold opening can tell from the snapshot that supplied these rows.
    var openingPlacement: TimelineOpeningPlacement?
}

/// One row of a page.
nonisolated package struct SourceRow: Sendable {
    /// The row's stable identity (DC 7.2).
    package let id: TimelineItemID
    /// Its position, for the next window toward either side.
    package let cursor: RowCursorPosition
    /// What it holds.
    package let content: SourceContent
}

/// Where a row sits.
nonisolated package enum RowCursorPosition: Sendable, Hashable {
    /// A main-sequence position: DC's window cursor.
    case main(WindowCursor)
    /// A position in a thread's order.
    case thread(OrderKey)

    /// The key, comparable within one sequence or thread.
    package var order: OrderKey {
        switch self {
        case .main(let cursor): cursor.order
        case .thread(let order): order
        }
    }
}

/// What a row holds.
nonisolated package enum SourceContent: Sendable {
    /// An event with what the snapshot knows about it.
    case event(SourceEvent)
    /// A gap: history not stored here, with its fill state.
    case gap(HistoryGap, GapFill)
    /// The start of reachable history.
    case boundary(TimelineBoundary)
}

/// One event as the builder needs it.
nonisolated package struct SourceEvent: Sendable {
    /// The name of its row: the transaction this device sent it under, so the row of a message on its way and the row
    /// of the message sent are one row whose name never changes (DC 12.6), else its event ID.
    package var rowName: TimelineItemID {
        sentAs.map(TimelineItemID.outgoing) ?? .event(id)
    }

    /// The event ID.
    package let id: EventId
    /// The sender.
    package let sender: UserId
    /// The sender's name in the room alone (`PersonName`), when the summary projection named the member.
    package let senderName: MemberNameLookup
    /// The outer type.
    package let type: EventType
    /// `origin_server_ts`, display only.
    package let timestamp: ServerInstant
    /// How far the envelope decoded.
    package let decode: DecodeOutcome
    /// Whether the stored bytes are the redacted form.
    package let redaction: RedactionState
    /// The stored bytes.
    package let raw: [UInt8]
    /// The decrypted payload of an encrypted event.
    package let decryption: DecryptionSource
    /// The confirmed edit that replaces the content, with its bytes.
    package let edit: EditSource
    /// The reaction groups.
    package let reactions: [ReactionGroup]
    /// The thread the event roots, when it has replies.
    package let thread: ThreadSummaryRead
    /// Which timeline the event belongs to.
    package let assignment: ThreadAssignmentRead
    /// The event it replies to, with what the snapshot holds of it.
    package let reply: ReplySource
    /// Whether the event's cleartext `m.relates_to` makes it an edit, and whether the relations index accepts it.
    package let replacement: ReplacementRelation
    /// How far the decrypted content can be trusted, read in the same snapshot (EI 1.23).
    package let authenticity: AuthenticityMark
    /// Whether the account's push rules highlight the event (a row's event only; a quoted event is never marked).
    package let highlight: PushHighlight
    /// The member an `m.room.member` event is about, with the room's name for them.
    package let memberSubject: MemberSubject
    /// Why the ring of a call invite was suppressed here, as the ledger recorded it (PN 1.9, CR-W7-21); `nil` for any
    /// other event and for an invite that rang or that the ledger never decided.
    package let ignoredRing: IgnoredRingReason?
    /// A redaction of it still queued or sending (CR-W14-20): a timeline page sets it from the room's queue in the page's
    /// snapshot; a quoted event or a thread-list root has none.
    package var pendingRedaction: PendingRedactionMark
    /// A reaction, edit or deletion of it held for want of a connection (DESIGN 3.12.3): a timeline page sets it from the
    /// room's queue in the page's snapshot; a quoted event or a thread-list root has none.
    package var heldRelation: HeldRelationMark = .none
    /// The transaction this device sent it under (`SentTransactions`), read for a row's own event: its row keeps the
    /// name its echo had (`rowName`). Nil for another sender's event, an own event sent from another device, and a
    /// quoted event.
    package var sentAs: TransactionId? = nil
    /// Whether a thread may start from it: its cleartext `m.relates_to` has no `rel_type` (`threading.md` 14 to 18).
    package let rooting: ThreadRooting
    /// Whether a redacted event was a reaction, an edit or a reference (`RelationsRead.changedAnother`): it shows
    /// nothing, as it showed nothing before it was removed (owner report R19).
    package var removedRelation: RemovedRelation = .none
    /// The repliers the replies bar shows when it roots a thread (DESIGN.md C53); a quoted event reads none.
    package var repliers: ThreadRepliers? = nil
    /// The account's keyword rules, on an event they may have highlighted, whose words its row marks (`messages/025`); none
    /// on an event that was not highlighted and on a quoted one.
    package var keywords: KeywordHighlights = .none
    /// The sender's picture in the room, which the row's avatar shows (C28): their member event's `avatar_url`.
    package var senderAvatar: MxcUri? = nil
    /// What the sender line shows dimmed beside the sender's name (`PersonAsides.inConversation`).
    package var senderAside: PersonAside? = nil
    /// When the edit that replaces the content was sent, display only; nil when unedited.
    package var editedAt: ServerInstant? = nil
    /// The first reactors other than the account of each reaction group, by its grouping key, named as the row's sender
    /// is (DESIGN.md C49); a group of a row read without them has no entry.
    package var reactors: [String: [SenderLabel]] = [:]
    /// Whether the room's pinned list names it: a timeline page sets it from the room's `m.room.pinned_events` in the
    /// page's snapshot; a quoted event has none.
    package var pinned: PinnedMark = .notPinned
    /// What an in-room verification request's line says: who asked whom and how its flow came out on this Mac (3.14.7);
    /// nil for any other event, and for a quoted one.
    package var verification: VerificationRequestLine? = nil
    /// A poll start's results (`PollFold`, MSC3381), with the account's queued vote; nil for any other event, for a
    /// quoted one, and for a removed poll.
    package var poll: PollRead? = nil
    /// The first voters of each of a poll start's answers, named, by answer ID (`PollVotersRead`); empty for any other
    /// event and for a poll read without results.
    package var pollFaces: [String: [PollVoter]] = [:]
}

/// Whether an event is an edit (`m.relates_to.rel_type` `m.replace`), read from its cleartext content only: an encrypted
/// edit's relation is sent in the clear (`event_replacements.md` 78, 119), and EI removes any copy from the payload.
nonisolated package enum ReplacementRelation: Sendable, Equatable {
    /// It is not an edit.
    case notAnEdit
    /// An edit that applies, or may apply once its original or its payload arrives: it folds into its original and
    /// shows no row (`valid`, `pendingDecryption`, `invalid(targetNotStored)`, or not indexed yet).
    case folded
    /// An edit the relations index refused for this reason: the event shows independently as an ordinary message, from
    /// its own top-level content (spec "Forming relationships between events": invalid relations are ignored).
    case ignored(RelationInvalidReason)
}

/// Whether a redacted event changed another event (`SourceEvent.removedRelation`).
nonisolated package enum RemovedRelation: Sendable, Equatable {
    /// It is not redacted, or nothing says it changed another event: a removed message shows as removed.
    case none
    /// A removed reaction, edit or reference: it shows nothing.
    case changedAnother
}

/// The member an `m.room.member` event is about.
nonisolated package enum MemberSubject: Sendable, Equatable {
    /// The event is not an `m.room.member` event, or its `state_key` is not a user ID.
    case notMembership
    /// The member (the `state_key`) and the room's name for them.
    case member(UserId, MemberNameLookup)
}

/// The event a message replies to (DC 8.6), read in the row's snapshot.
nonisolated package enum ReplySource: Sendable {
    /// It replies to nothing, or only as a thread's fallback (`is_falling_back`), or it is a quoted event, whose
    /// own target is not followed.
    case none
    /// It replies to this event.
    case to(EventId, ReferencedSource)
}

/// What the snapshot holds of an event a row refers to (DC 8.5, 8.6): a reply's target, a thread's root.
nonisolated package indirect enum ReferencedSource: Sendable {
    /// Stored in the row's room, placed or unplaced, read as a row is (without reactions, thread or reply).
    case stored(SourceEvent)
    /// Not stored: where its fetch by ID stands.
    case missing(MissingEvent)
    /// Stored, from a sender the account blocked (DC 9.9): the timeline hides its row, so nothing of it is read.
    case blocked
}

/// The decryption of one event, without what it is computed from.
nonisolated package enum DecryptionSource: Sendable {
    /// The event is not encrypted.
    case notEncrypted
    /// The payload's inner type and content.
    case decrypted(DecryptedContents)
    /// Undecryptable for this reason (EI 1.20).
    case undecryptable(UndecryptableReason)
    /// Encrypted, and no decryption record exists yet.
    case pending
    /// The stored payload could not be read back.
    case defective
}

/// The edit that replaces an event's content (DC 8.3).
nonisolated package enum EditSource: Sendable {
    /// Not edited.
    case unedited
    /// Edited; the content of the edit's `m.new_content`, decrypted when the edit was encrypted.
    case edited(EditContent)
}

/// The content an edit carries.
nonisolated package enum EditContent: Sendable {
    /// The edit's stored envelope bytes, clear.
    case clear(EditEnvelope)
    /// The edit's decrypted payload, with the authenticity of its session.
    case decrypted(DecryptedContents, MessageAuthenticity)
    /// The edit is encrypted and not decrypted (yet): the original content stays shown, marked edited.
    case notDecrypted
}

/// The stored bytes of a clear edit.
nonisolated package struct EditEnvelope: Sendable {
    /// The envelope's bytes; its `content` carries `m.new_content`.
    package let raw: [UInt8]
}

/// Where the read marker goes.
nonisolated package enum ReadMarkerSource: Sendable, Equatable {
    /// No marker (a thread, or the position precedes everything).
    case none
    /// After the row with the greatest key not after this main-sequence key.
    case after(OrderKey)
    /// Above the first unread event, the one with this main-sequence key (`UnreadStart`): the line marks exactly where the
    /// count's unread messages start.
    case before(OrderKey)
}

/// What a conversation's window holds of where its unread messages start (R10): while the person may be reading the
/// window, the New line and the bar over the transcript stay where they were when the conversation was opened (or when the
/// person came back to it), whatever is read meanwhile, even once the store counts nothing unread, until the conversation
/// is left or Mark as Read is pressed, as Slack's do (owner report R10, the lead's decisions 2026-11-17, 2026-11-22 and
/// 2026-12-07). While the window is away, they follow the store (`UnreadHoldBox.away()`).
///
/// ```swift
/// let shown = parameters.unread.start(live: try UnreadStart.first(room: nid, roomId: room, account: me, in: snapshot))
/// ```
nonisolated package enum UnreadHold: Sendable, Equatable {
    /// Nothing held yet: the line and the bar follow the store's answer.
    case live
    /// The answer the window first showed: the first unread event's key and the count and time the bar says.
    case held(OrderKey, UnreadSince)
    /// Mark as Read (the bar's button, Escape) was pressed: no line and no bar while the store still counts what the
    /// receipt is about to clear.
    case dismissed
    /// The window showed nothing unread while the person read it: messages arriving meanwhile get no line and no bar, as
    /// Slack's open channel takes them in, until the window is away or a message is marked unread.
    case caughtUp

    /// Where the line and the bar say unread starts, given the store's answer `live`: what is held, whatever the store
    /// counts now, else the store's answer until something is held.
    package func start(live: UnreadStartPosition) -> UnreadStartPosition {
        switch self {
        case .live: return live
        case .held(let key, let since): return .event(key, since)
        case .dismissed, .caughtUp: return .nothingUnread
        }
    }

    /// The hold after a window read showed `shown` while the store counted anything unread (`anythingUnread`), or nil
    /// when it stays: the first answer is held while the person reads; a window holding nothing is caught up once the
    /// store counts nothing.
    package func next(shown: UnreadStartPosition, anythingUnread: Bool) -> UnreadHold? {
        guard anythingUnread else {
            switch self {
            case .held, .caughtUp: return nil
            case .live, .dismissed: return .caughtUp
            }
        }
        guard case .live = self, case .event(let key, let since) = shown else {
            return nil
        }
        return .held(key, since)
    }
}

/// What one conversation's window holds of where its unread messages start, across its reads (`UnreadHold`): each read
/// takes the store's answer and keeps the first one, so holding it costs no read of its own (a cold room opens with the
/// same two reads as before); Mark as Read sets it aside. It also keeps the message a window opened at the read position
/// landed on, which the window stays at whatever is read or marked read afterwards.
///
/// The hold is for the person reading: while the window is away (not key and visible, the session locked, the transcript
/// under another tab) every read shows the store's answer and holds that, and so does the first read once the person may
/// read it again, so what was read on another device meanwhile is never left under the line, even when no read ran while
/// the store counted nothing unread (the lead's decision 2026-11-22).
///
/// ```swift
/// let held = box.take(live: try UnreadStart.first(room: nid, roomId: room, account: me, in: snapshot), opensAtReadPosition: true)
/// ```
nonisolated package final class UnreadHoldBox: Sendable, Equatable {
    /// The hold and the landing.
    private struct State: Sendable {
        /// What is held.
        var hold = UnreadHold.live
        /// The first unread message the window landed on, once it did.
        var landing: OrderKey?
        /// Whether the person may be reading the window.
        var reading = UnreadHoldReading.reading
        /// The boundary captured before this window's own opening read cleared the sidebar.
        var selectedBoundary: UnreadHold?
        /// The newest stored position when the reader moved away from the live end.
        var historyTail: WindowCursor?
    }

    /// The state, behind a lock: reads run off the main actor.
    private let state = Mutex(State())

    /// A box holding nothing yet.
    package init() {}

    /// What a read shows given the store's answer `live`, and the message the window landed on when it opens at the
    /// read position (`opensAtReadPosition`); the first answer is held from now on, while the person reads.
    package func take(live: UnreadStartPosition, opensAtReadPosition: Bool) -> (shown: UnreadStartPosition, landing: OrderKey?) {
        state.withLock { state in
            let shown: UnreadStartPosition
            if let boundary = state.selectedBoundary {
                shown = boundary.start(live: live)
            } else if state.reading == .reading {
                shown = state.hold.start(live: live)
                if let next = state.hold.next(shown: shown, anythingUnread: live != .nothingUnread) {
                    state.hold = next
                }
            } else {
                shown = live
                state.hold = UnreadHold.live.next(shown: live, anythingUnread: live != .nothingUnread) ?? .live
                if state.reading == .returned {
                    state.reading = .reading
                }
            }
            if opensAtReadPosition, state.landing == nil, case .event(let key, _) = shown {
                state.landing = key
            }
            return (shown, state.landing)
        }
    }

    /// Keeps the opening's New line while its read command clears the conversation's badge and store count.
    func keepSelectedBoundary() {
        state.withLock { state in
            if case .held = state.hold { state.selectedBoundary = state.hold }
        }
    }

    /// A linked message may be missing until /context returns. Capture the main
    /// sequence's tail even in that first empty window. Filling a gap or extending
    /// the window backward must never turn earlier history into new arrivals.
    func arrivalsAfter(_ main: SequencePosition, edge: LiveEdgeState) -> OrderKey? {
        state.withLock { state in
            guard case .notAtLiveEnd = edge, let end = main.order else {
                state.historyTail = nil
                return nil
            }
            guard let tail = state.historyTail, tail.sequence == main.sequence else {
                state.historyTail = WindowCursor(sequence: main.sequence, order: end)
                return nil
            }
            return end > tail.order ? tail.order : nil
        }
    }

    /// Mark as Read was pressed: no line and no bar until the store counts something unread again after it counted
    /// nothing.
    package func dismiss() {
        state.withLock {
            $0.hold = .dismissed
            $0.selectedBoundary = nil
        }
    }

    /// The conversation was marked unread from a message: the line and the bar follow the store's next answer, the new
    /// boundary, and hold it from then on.
    package func release() {
        state.withLock {
            $0.hold = .live
            $0.selectedBoundary = nil
        }
    }

    /// The window is away: from now on each read shows the store's answer, until the person may read it again.
    package func away() {
        state.withLock { $0.reading = .away }
    }

    /// The person may read the window again: the next read shows the store's answer and holds it from then on. Whether
    /// the window was away since that read, so a read must be asked for now (no later read, one the person's own receipt
    /// asks for among them, may be the one that moves the line).
    package func returned() -> Bool {
        state.withLock { state in
            switch state.reading {
            case .reading:
                return false
            case .away, .returned:
                state.reading = .returned
                return true
            }
        }
    }

    /// The same box: the parameters of one window hold one box for life.
    package static func == (lhs: UnreadHoldBox, rhs: UnreadHoldBox) -> Bool {
        lhs === rhs
    }
}

/// Whether the person may be reading a conversation's window, as its unread hold sees it.
nonisolated package enum UnreadHoldReading: Sendable, Equatable {
    /// The person may be reading: the hold keeps the line.
    case reading
    /// The window is away: every read shows the store's answer.
    case away
    /// The person may read it again: the next read shows the store's answer, then the hold keeps it.
    case returned
}

/// The decisions a cold opening makes as its timeline becomes known.
nonisolated enum TimelineOpeningPlacement: Equatable, Sendable {
    /// The initial page has no unread line. A later page can supply unread history that predates the opening.
    case awaitingUnread
    /// The opening found the first unread message it should place.
    case unread
    /// The first unread message arrived as new activity after opening. Stay with the established live end.
    case liveEnd

    /// The rows to read for this placement.
    var anchor: TimelineAnchor { self == .unread ? .readPosition : .liveEnd }
}

/// The decision shared by the snapshot reader and the main-actor cold timeline.
nonisolated final class TimelineOpening: Sendable, Equatable {
    /// When the reader opened the conversation, compared with the first unread message's recorded send time.
    private let openedAt: ServerInstant
    /// The opening decision accepted by the model. Unread sent before the opening that a later page brings, below the
    /// rows drawn or above them (the history sync bringing the read position from a gap, as one sync limited to its 20
    /// newest events leaves it: window check B46, N28W-3), is unread the opening missed: it lands there once. A person who
    /// scrolled or typed meanwhile ended the opening (`TimelineModel.keepOpeningPosition()`), so history arriving above
    /// the rows they read never moves them (row B33).
    private let choice = Mutex<TimelineOpeningPlacement?>(nil)

    /// Keeps the opening boundary for pages that arrive after the first one.
    init(openedAt: ServerInstant) {
        self.openedAt = openedAt
    }

    /// The opening decision already applied, if any.
    var applied: TimelineOpeningPlacement? { choice.withLock { $0 } }

    /// The first page can place unread directly. Later pages can only restore unread history from before the opening.
    func placement(for unread: UnreadStartPosition) -> TimelineOpeningPlacement {
        let earlier = applied
        if let earlier, earlier != .awaitingUnread {
            return earlier
        }
        guard case .event(_, let since) = unread else {
            return .awaitingUnread
        }
        if earlier == nil {
            return .unread
        }
        return since.firstSent <= openedAt ? .unread : .liveEnd
    }

    /// Records the applied page's decision. A settled opening keeps that decision.
    func apply(_ placement: TimelineOpeningPlacement) {
        choice.withLock { choice in
            if choice == nil || choice == .awaitingUnread {
                choice = placement
            }
        }
    }

    /// The identity of this opening travels with the timeline's parameters.
    static func == (lhs: TimelineOpening, rhs: TimelineOpening) -> Bool { lhs === rhs }
}

/// Reads a timeline page inside one snapshot (DC 7.8, PERF-07): the window statement, then per event row the
/// point reads of DC's relations, summaries and EI's decryption results, never a second hop.
nonisolated struct TimelineSnapshot {
    /// This device of the account: its user for the read position and the push rules, the device for authenticity.
    let own: OwnDevice

    /// Only the gallery may omit messages. Conversation, search and thread windows need every row.
    var purpose = Purpose.conversation
    var documents: TimelineDocuments? = nil
    /// The room ID returned by this account's successful creation, for local echoes only.
    var createdRoom: RoomId? = nil

    enum Purpose {
        case conversation
        case gallery(includingLinks: Bool)
    }

    /// The account's own user.
    private var account: UserId {
        own.user
    }

    /// The page `parameters` names.
    func read(_ parameters: TimelineParameters, forThreadsTab: Bool = false, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> TimelinePage {
        guard case .interned(let roomNid) = try snapshot.lookup(parameters.room) else {
            if case .main = parameters.thread, parameters.room == createdRoom, parameters.anchor == .liveEnd || parameters.anchor == .readPosition {
                return try beforeHistory(parameters.room, in: snapshot)
            }
            return TimelinePage(rows: [], liveEdge: .notAtLiveEnd, readPosition: .none, room: parameters.room, serverNotices: .untagged, focused: nil)
        }
        switch parameters.thread {
        case .main: return try readMain(parameters, roomNid: roomNid, in: snapshot)
        case .thread(let root): return try readThread(parameters, root: root, forCard: forThreadsTab, in: snapshot)
        }
    }

    /// A send can already be in the outbox when sync still owes us the first
    /// sequence. Only show local echoes here. Membership, encryption and delivery
    /// continue to come from the store.
    private func beforeHistory(_ room: RoomId, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> TimelinePage {
        let profile = try StoredMemberNames.profile(of: account, preferring: room, in: snapshot)
        var page = TimelinePage(rows: [], liveEdge: .sealed, readPosition: .none, room: room, serverNotices: .untagged, focused: nil)
        if case .named(let name) = profile.name { page.ownName = .named(name) }
        page.ownAvatar = profile.photo.uri
        return page
    }

    /// A main-timeline page.
    private func readMain(_ parameters: TimelineParameters, roomNid: RoomNid, in snapshot: borrowing ReadTransaction) throws(StoreFailure)
        -> TimelinePage
    {
        guard let main = try snapshot.query(TimelinePositionQuery.mainOfRoom, roomNid.value).first else {
            if parameters.anchor == .liveEnd || parameters.anchor == .readPosition {
                switch try RoomFacts(account: account).ownMembership(of: parameters.room, in: snapshot) {
                case .known(.joined): return try beforeHistory(parameters.room, in: snapshot)
                case .unknown where parameters.room == createdRoom: return try beforeHistory(parameters.room, in: snapshot)
                default: break
                }
            }
            return TimelinePage(rows: [], liveEdge: .notAtLiveEnd, readPosition: .none, room: parameters.room, serverNotices: .untagged, focused: nil)
        }
        let count = Int64(parameters.rows.value)
        var windowRows: [TimelineRow]
        var focused: EventId?
        // Where unread starts, as the sidebar's count reads it (R10), held as the window holds it: the New line, the bar
        // and the landing follow it.
        let live: UnreadStartPosition
        let depth: ReadDepth
        let serverNotices: ServerNoticeRoom
        switch purpose {
        case .conversation:
            let context = try EventHighlights.timeline(room: parameters.room, nid: roomNid, account: account, in: snapshot)
            live = context.unread
            depth = .row(context.highlights)
            serverNotices = context.serverNotices
        case .gallery:
            // Files read the event with its effective edit and disclosure, without row highlights.
            live = .nothingUnread
            depth = .referenced
            serverNotices = try ServerNoticeRoom.of(roomNid, in: snapshot)
        }
        let opening = parameters.opening?.placement(for: live)
        let anchor = opening?.anchor ?? parameters.anchor
        let held = parameters.unread?.take(live: live, opensAtReadPosition: anchor == .readPosition) ?? (shown: live, landing: nil)
        let unreadStart = held.shown
        switch anchor {
        case .liveEnd:
            windowRows = try snapshot.query(LatestWindowRowsQuery.rows, Parameters(main.sequence, count)).reversed()
        case .before(let cursor):
            switch (parameters.continuationOverlap, parameters.anchorRow) {
            case (let overlap?, _):
                windowRows = try snapshot.query(WindowRowsQuery.from, Parameters(cursor.sequence, cursor.order, Int64(overlap)))
            case (nil, .excluded):
                windowRows = try snapshot.query(WindowRowsQuery.before, Parameters(cursor.sequence, cursor.order, count)).reversed()
            case (nil, .included):
                let own = try snapshot.query(WindowRowsQuery.from, Parameters(cursor.sequence, cursor.order, 1))
                let before = try snapshot.query(WindowRowsQuery.before, Parameters(cursor.sequence, cursor.order, count - Int64(own.count))).reversed()
                windowRows = Array(before) + own
            }
        case .after(let cursor):
            switch (parameters.continuationOverlap, parameters.anchorRow) {
            case (let overlap?, _):
                let own = try snapshot.query(WindowRowsQuery.from, Parameters(cursor.sequence, cursor.order, 1)).filter { $0.cursor == cursor }
                let before = try snapshot.query(WindowRowsQuery.before, Parameters(cursor.sequence, cursor.order, Int64(overlap - own.count)))
                windowRows = Array(before.reversed()) + own
            case (nil, .excluded): windowRows = try snapshot.query(WindowRowsQuery.after, Parameters(cursor.sequence, cursor.order, count))
            case (nil, .included): windowRows = try snapshot.query(WindowRowsQuery.from, Parameters(cursor.sequence, cursor.order, count))
            }
        case .around(let event):
            let centre = try FocusResolution.centre(of: event, room: roomNid, in: snapshot)
            focused = centre?.event
            windowRows = try centre.map { centre throws(StoreFailure) in try around(centre.position, count: count, in: snapshot) } ?? []
        case .readPosition:
            // The window stays at the message it landed on: Mark as Read, or reading every message, never moves it.
            let landed: OrderKey? =
                switch (held.landing, unreadStart) {
                case (let landing?, _): landing
                case (nil, .event(let key, _)): key
                case (nil, .nothingUnread): nil
                }
            if let landed {
                // Keep the normal read-position window: asking for a second page immediately can move the anchor
                // away from the New line before the reader scrolls.
                let readableRows = max(count, Int64(TimelineRows.page.value))
                windowRows = try fromFirstUnread(FocusPosition(sequence: main.sequence, order: landed), count: readableRows, in: snapshot)
            } else {
                windowRows = try snapshot.query(LatestWindowRowsQuery.rows, Parameters(main.sequence, count)).reversed()
            }
        case .threadBefore, .threadAfter:
            windowRows = try snapshot.query(LatestWindowRowsQuery.rows, Parameters(main.sequence, count)).reversed()
        }
        let pins = try PinnedEventsReading.pinnedEvents(of: roomNid, in: snapshot)
        let marks = RowMarks(
            redactions: try OutgoingRedactions.pending(in: parameters.room, account: account, in: snapshot),
            held: try OutgoingHeld.relations(in: parameters.room, in: snapshot),
            pinned: Set(pins), pinner: try pinner(of: roomNid, room: parameters.room, pins: pins, in: snapshot))
        let clear = try ClearArrival.room(roomNid, in: snapshot)
        let plain: Set<EventNid>
        if case .conversation = purpose {
            let events = windowRows.compactMap { row -> EventNid? in
                if case .event(let event) = row.content { return event.nid }
                return nil
            }
            plain = try RelationsRead.plainMainEvents(among: events, in: snapshot)
        } else {
            plain = []
        }
        var names = SenderNames()
        func readRow(_ row: TimelineRow, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> SourceRow {
            let content = try content(of: row, room: parameters.room, names: &names, depth: depth, clear: clear, plain: plain, in: snapshot)
            return SourceRow(id: Self.name(of: row.id, showing: content), cursor: .main(row.cursor), content: Self.marking(content, with: marks))
        }
        var rows: [SourceRow]
        switch purpose {
        case .conversation:
            rows = try windowRows.map { row throws(StoreFailure) in try readRow(row, in: snapshot) }
        case .gallery(let links):
            var edits: Set<EventNid> = []
            if let first = windowRows.first?.cursor, let last = windowRows.last?.cursor {
                edits = Set(try snapshot.query(GalleryEditsQuery.inWindow, Parameters(first.sequence, first.order, last.order)))
            }
            // Keep the boundary and its neighbour verbatim. They determine the next cursor and
            // whether a leading gap before the creation event is really the start of the room.
            rows = []
            for (index, row) in windowRows.enumerated() {
                if index >= 2, Self.omitsFromGallery(row, includingLinks: links, edits: edits) { continue }
                rows.append(try readRow(row, in: snapshot))
            }
        }
        var examinedStart = windowRows.first?.cursor
        if parameters.continuationOverlap != nil {
            let direction: (WindowEdge, WindowCursor)? =
                switch anchor {
                case .before(let cursor): (.older, cursor)
                case .after(let cursor): (.newer, cursor)
                default: nil
                }
            if let (edge, cursor) = direction {
                let builder = TimelineBuilder(
                    classifier: EventClassifier(account: account, thread: .main, serverNotices: serverNotices, formatter: parameters.formatter, documents: documents),
                    formatter: parameters.formatter, visibility: parameters.visibility)
                let (stored, added, _) = try readContinuation(
                    toward: edge, from: cursor, budget: min(count, Int64(TimelineRows.storedCap)) * 2, builder: builder, readRow: readRow, in: snapshot)
                switch edge {
                case .older:
                    windowRows = stored + windowRows
                    rows = added + rows
                case .newer:
                    windowRows += stored
                    rows += added
                }
                examinedStart = windowRows.first?.cursor
            }
        } else if !parameters.visibility.hidden.isEmpty, anchor == .liveEnd || anchor == .readPosition {
            let builder = TimelineBuilder(
                classifier: EventClassifier(account: account, thread: .main, serverNotices: serverNotices, formatter: parameters.formatter, documents: documents),
                formatter: parameters.formatter, visibility: parameters.visibility)
            var empty = builder.historyPrefix(in: rows, drawingAtMost: 1).drawn == 0
            if empty, anchor == .readPosition, case .notAtLiveEnd = Self.liveEdge(of: windowRows, main: main) {
                // An unread landing made up of hidden activity should still open on the newest visible messages.
                windowRows = try snapshot.query(LatestWindowRowsQuery.rows, Parameters(main.sequence, count)).reversed()
                rows = try windowRows.map { row throws(StoreFailure) in try readRow(row, in: snapshot) }
                examinedStart = windowRows.first?.cursor
                empty = builder.historyPrefix(in: rows, drawingAtMost: 1).drawn == 0
            }
            if empty, let first = examinedStart {
                let (stored, added, oldest) = try readContinuation(
                    toward: .older, from: first, budget: count, seekingVisible: true, builder: builder, readRow: readRow, in: snapshot)
                windowRows = stored + windowRows
                rows = added + rows
                examinedStart = oldest
            }
        }
        let liveEdge = Self.liveEdge(of: windowRows, main: main)
        let storedBefore = try examinedStart.map { first throws(StoreFailure) in
            try !snapshot.query(WindowRowsQuery.before, Parameters(first.sequence, first.order, 1)).isEmpty
        } ?? false
        // Snapshots merged by earlier versions could leave a gap in front of the very first create
        // event. Interpret only that pair as the room start, keeping the cursor a repair would use.
        if !storedBefore, rows.count >= 2, case .gap = rows[0].content,
            case .main(let cursor) = rows[0].cursor, cursor.sequence == main.sequence, cursor == examinedStart,
            case .event(let first) = rows[1].content, first.type.rawValue == "m.room.create", StateEnvelope(first.raw).stateKey == ""
        {
            rows[0] = SourceRow(
                id: .boundary(cursor.sequence, .roomStart, cursor.order), cursor: .main(cursor), content: .boundary(.roomStart))
        }
        if case .gallery = purpose {
            // The gallery only pages backwards. It needs neither the unread overlay nor a separate
            // copy of the newest messages and mentioned people in every window it walks.
            var page = TimelinePage(rows: rows, liveEdge: liveEdge, readPosition: .none, room: parameters.room, serverNotices: serverNotices, focused: nil)
            page.storedBefore = storedBefore
            page.omittedMessages = windowRows.count - rows.count
            return page
        }
        let storedAfter = try windowRows.last.map { last throws(StoreFailure) in
            try !snapshot.query(WindowRowsQuery.after, Parameters(last.cursor.sequence, last.cursor.order, 1)).isEmpty
        } ?? false
        var newestBeyond: [SourceRow] = []
        if let after = parameters.unread?.arrivalsAfter(main, edge: liveEdge) {
            let shown = Set(windowRows.map(\.id))
            let newest = try snapshot.query(LatestWindowRowsQuery.rows, Parameters(main.sequence, Self.newestBeyondRows))
            for row in newest.prefix(while: { $0.cursor.order > after }).reversed() where !shown.contains(row.id) {
                let content = try content(of: row, room: parameters.room, names: &names, depth: depth, clear: clear, in: snapshot)
                newestBeyond.append(SourceRow(id: row.id, cursor: .main(row.cursor), content: content))
            }
        }
        let readPosition: ReadMarkerSource =
            switch unreadStart {
            case .event(let key, _) where Self.isMain(windowRows, main: main): .before(key)
            case .event, .nothingUnread: .none
            }
        let directness: Directness =
            switch try RoomSummaryRead.summary(of: parameters.room, in: snapshot) {
            case .summarised(let summary): summary.directness
            case .notSummarised: .notDirect
            }
        var page = TimelinePage(
            rows: rows, liveEdge: liveEdge, readPosition: readPosition, room: parameters.room, serverNotices: serverNotices,
            focused: focused, ownName: try names.name(of: account, in: parameters.room, snapshot: snapshot),
            ownAvatar: try names.avatar(of: account, in: parameters.room, snapshot: snapshot), directness: directness)
        page.unreadStart = unreadStart
        page.anythingUnread = live != .nothingUnread
        page.openingPlacement = opening
        let events = MentionedPeople.events(of: rows)
        (page.mentionedNames, page.unknownMentioned) = try MentionedPeople.names(in: events, room: parameters.room, names: &names, snapshot: snapshot)
        page.mentionedRooms = try MentionedRooms.rooms(in: events, snapshot: snapshot)
        page.storedBefore = storedBefore
        page.storedAfter = storedAfter
        page.newestBeyond = newestBeyond
        return page
    }

    /// Read adjacent batches in the same snapshot as the overlap. A batch of hidden events uses the scan budget but
    /// leaves room for more history. An empty opening with filtered activity can seek past any number of such batches
    /// before spending its budget on the surrounding history. A gap or boundary makes a batch worth retaining.
    private func readContinuation(
        toward edge: WindowEdge, from cursor: WindowCursor, budget: Int64, seekingVisible: Bool = false, builder: TimelineBuilder,
        readRow: (TimelineRow, borrowing ReadTransaction) throws(StoreFailure) -> SourceRow, in snapshot: borrowing ReadTransaction
    ) throws(StoreFailure) -> ([TimelineRow], [SourceRow], WindowCursor) {
        let statement: WindowRowsQuery = edge == .older ? .before : .after
        var scanned = cursor
        var stored: [TimelineRow] = []
        var source: [SourceRow] = []
        var remaining = TimelineRows.page.value
        var inMembershipRun = false
        var seeking = seekingVisible
        var receiptTail: (TimelineRow, SourceRow)?
        while Int64(stored.count) < budget, remaining > 0, !Task.isCancelled {
            let page = Int64(TimelineRows.page.value)
            let limit = seeking ? page : min(budget - Int64(stored.count), page)
            let batch = try snapshot.query(statement, Parameters(cursor.sequence, scanned.order, limit))
            guard let last = batch.last else { break }
            let rows = try batch.map { row throws(StoreFailure) in try readRow(row, snapshot) }
            let prefix = builder.historyPrefix(in: rows, drawingAtMost: remaining, inMembershipRun: &inMembershipRun)
            if seeking, prefix.drawn == 0 {
                // Keep the newest hidden event from someone else among the discarded batches, so the receipt
                // can advance over it even when every newer hidden event belongs to this account.
                if receiptTail == nil, let index = rows.firstIndex(where: { row in
                    if case .event(let event) = row.content { event.sender != account } else { false }
                }) {
                    receiptTail = (batch[index], rows[index])
                }
                scanned = last.cursor
                continue
            }
            seeking = false
            scanned = batch[prefix.stored - 1].cursor
            stored += batch.prefix(prefix.stored)
            source += rows.prefix(prefix.stored)
            remaining -= prefix.drawn
            if batch.count < limit { break }
        }
        if let (row, event) = receiptTail {
            stored.insert(row, at: 0)
            source.insert(event, at: 0)
        }
        if edge == .older {
            stored.reverse()
            source.reverse()
        }
        return (stored, source, scanned)
    }

    /// The newest rows a page holds beyond a window that does not reach them (`TimelinePage.newestBeyond`).
    static let newestBeyondRows: Int64 = 50

    /// A thread page: the newest rows of the thread's order.
    private func readThread(_ parameters: TimelineParameters, root: EventId, forCard: Bool, in snapshot: borrowing ReadTransaction) throws(StoreFailure)
        -> TimelinePage
    {
        guard case .interned(let reference) = try snapshot.lookup(root) else {
            return TimelinePage(rows: [], liveEdge: .notAtLiveEnd, readPosition: .none, room: parameters.room, serverNotices: .untagged, focused: nil)
        }
        let window = try threadWindow(root: reference.nid.value, anchor: parameters.anchor, count: Int64(parameters.rows.value), in: snapshot)
        let threadRows = window.rows
        var pinned: [EventId] = []
        var pinner = Pinner.unknown
        if case .interned(let roomNid) = try snapshot.lookup(parameters.room) {
            pinned = try PinnedEventsReading.pinnedEvents(of: roomNid, in: snapshot)
            pinner = try self.pinner(of: roomNid, room: parameters.room, pins: pinned, in: snapshot)
        }
        let marks = RowMarks(
            redactions: try OutgoingRedactions.pending(in: parameters.room, account: account, in: snapshot),
            held: try OutgoingHeld.relations(in: parameters.room, in: snapshot), pinned: Set(pinned), pinner: pinner)
        let highlights = try EventHighlights.prepare(room: parameters.room, account: account, in: snapshot)
        let clear = try ClearArrival.room(parameters.room, in: snapshot)
        var names = SenderNames()
        var rows: [SourceRow] = []
        for row in threadRows {
            switch row.content {
            case .gap(let gap, let fill):
                rows.append(SourceRow(id: .threadGap(gap), cursor: .thread(row.order), content: .gap(.thread(gap), fill)))
            case .event(let columns):
                let event = try SourceEventReader(room: parameters.room, own: own, clear: clear, names: names)
                    .read(columns.event, nid: columns.nid, highlights: highlights, in: snapshot)
                names = event.names
                rows.append(SourceRow(id: event.event.rowName, cursor: .thread(row.order), content: Self.marking(.event(event.event), with: marks)))
            }
        }
        let serverNotices: ServerNoticeRoom =
            switch try snapshot.lookup(parameters.room) {
            case .interned(let roomNid): try ServerNoticeRoom.of(roomNid, in: snapshot)
            case .notInterned: .untagged
            }
        var page = TimelinePage(
            rows: rows, liveEdge: .notAtLiveEnd, readPosition: .none, room: parameters.room, serverNotices: serverNotices, focused: nil,
            ownName: try names.name(of: account, in: parameters.room, snapshot: snapshot),
            ownAvatar: try names.avatar(of: account, in: parameters.room, snapshot: snapshot))
        let rootRead = try storedThreadEvent(root, room: parameters.room, names: names, highlights: highlights, clear: clear, in: snapshot)
        if let rootRead, case .event(let marked) = Self.marking(.event(rootRead), with: marks) {
            page.threadRoot = marked
        }
        page.holdsThreadNewest = window.newest
        // The first live reply can establish a thread order with just that one event. A summary
        // card can still preview its predecessor from the room when the two orders agree at
        // their overlap. The thread timeline keeps its own gaps, cursors and receipts.
        let ordered = rows.lazy.compactMap { row -> EventId? in
            if case .event(let event) = row.content { return event.id }
            return nil
        }
        if case .liveEnd = parameters.anchor, ordered.isEmpty || (forCard && ordered.count < parameters.rows.value) {
            let summary = if let rootRead { rootRead.thread } else { try RelationsRead.threadSummary(of: root, in: snapshot) }
            if case .summary(let summary) = summary, ordered.isEmpty || summary.knownReplies > ordered.count {
                let replies = try RelationsRead.previewReplies(of: root, summary: summary, limit: parameters.rows.value, in: snapshot)
                let prefix = replies.suffix(ordered.count).elementsEqual(ordered) ? replies.dropLast(ordered.count) : []
                for id in prefix {
                    if let reply = try storedThreadEvent(id, room: parameters.room, names: names, highlights: highlights, clear: clear, in: snapshot),
                        case .event(let marked) = Self.marking(.event(reply), with: marks)
                    {
                        page.storedThreadReplies.append(marked)
                    }
                }
            }
        }
        // An immediate read can land between the commit that counted our reply and the
        // one that appends it to the thread order. Keep the echo in its own position,
        // but let the divider recognise the send already in the count.
        if !forCard, window.newest, let rootRead, case .summary(let summary) = rootRead.thread,
            !ordered.contains(summary.latest), !page.storedThreadReplies.contains(where: { $0.id == summary.latest }),
            let reply = try storedThreadEvent(summary.latest, room: parameters.room, names: names, highlights: highlights, clear: clear, in: snapshot),
            reply.sender == account
        {
            page.countedSend = reply
        }
        let events = [page.threadRoot].compactMap { $0 } + page.storedThreadReplies + MentionedPeople.events(of: rows)
        (page.mentionedNames, page.unknownMentioned) = try MentionedPeople.names(in: events, room: parameters.room, names: &names, snapshot: snapshot)
        page.mentionedRooms = try MentionedRooms.rooms(in: events, snapshot: snapshot)
        return page
    }

    /// A thread window's rows, oldest first, and whether they are the thread's newest: the newest `count` rows, unless
    /// the card moved back from them, when the rows before its key (`threadBefore`) or after it (`threadAfter`, its
    /// newest rows again once fewer than `count` follow the key).
    private func threadWindow(root: Int64, anchor: TimelineAnchor, count: Int64, in snapshot: borrowing ReadTransaction) throws(StoreFailure)
        -> (rows: [ThreadRow], newest: Bool)
    {
        switch anchor {
        case .threadBefore(let key):
            return (try snapshot.query(ThreadWindowRowsQuery.before, Parameters(root, count, key)).reversed(), false)
        case .threadAfter(let key):
            let after = try snapshot.query(ThreadWindowRowsQuery.after, Parameters(root, count + 1, key))
            if after.count > Int(count) {
                return (Array(after.prefix(Int(count))), false)
            }
        case .around(let event):
            if case .interned(let reference) = try snapshot.lookup(event),
                let key = try snapshot.query(ThreadReadingOrder.ofEvent, Parameters(root, reference.nid)).first
            {
                let before = try snapshot.query(ThreadWindowRowsQuery.before, Parameters(root, count / 2, key))
                let remaining = count - Int64(before.count)
                let after = try snapshot.query(ThreadWindowRowsQuery.atOrAfter, Parameters(root, remaining + 1, key))
                return (Array(before.reversed()) + after.prefix(Int(remaining)), after.count <= Int(remaining))
            }
        case .liveEnd, .before, .after, .readPosition:
            break
        }
        return (try snapshot.query(ThreadRowsQuery.latest, Parameters(root, count)).reversed(), true)
    }

    /// Reads a root or cached reply by ID, respecting the room and the account's ignored senders.
    private func storedThreadEvent(
        _ event: EventId, room: RoomId, names: SenderNames, highlights: EventHighlights, clear: ClearArrivalRoom,
        in snapshot: borrowing ReadTransaction
    ) throws(StoreFailure) -> SourceEvent? {
        guard case .stored(let loaded) = try KnownFetch.read(event, in: room, snapshot),
            let row = try snapshot.query(ReferencedEventQuery.byNid, loaded.nid.value).first, !row.blocked
        else {
            return nil
        }
        return try SourceEventReader(room: room, own: own, clear: clear, names: names)
            .read(row.columns(of: event), nid: loaded.nid, highlights: highlights, in: snapshot)
            .event
    }

    /// The name of the window row `id` holding `content`: an own event sent from this device takes its transaction's
    /// name (`SourceEvent.rowName`), every other row keeps the window's.
    private static func name(of id: TimelineItemID, showing content: SourceContent) -> TimelineItemID {
        guard case .event(let event) = content else {
            return id
        }
        return event.rowName
    }

    /// Who last changed `room`'s pins, named as its rows name people; read only while something is pinned.
    private func pinner(of roomNid: RoomNid, room: RoomId, pins: [EventId], in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> Pinner {
        guard !pins.isEmpty, let user = try PinnedEventsReading.pinner(of: roomNid, in: snapshot) else {
            return .unknown
        }
        if user == account {
            return .you
        }
        var names = SenderNames()
        switch try names.name(of: user, in: room, snapshot: snapshot) {
        case .named(let name): return .person(name)
        case .notNamed: return .person(UserText(user.rawValue))
        }
    }

    /// `content` with what `marks` says of its event: its pending redaction and whether it is pinned.
    private static func marking(_ content: SourceContent, with marks: RowMarks) -> SourceContent {
        guard case .event(var event) = content else {
            return content
        }
        if let redaction = marks.redactions[event.id] {
            event.pendingRedaction = .pending(redaction)
        }
        if let held = marks.held[event.id] {
            event.heldRelation = .held(held)
        }
        if marks.pinned.contains(event.id) {
            event.pinned = .pinned(by: marks.pinner)
        }
        return .event(event)
    }

    /// The rows around a placed event in any sequence of the room, `main` or an island (DC 7.5): half before it, the
    /// rest from it on, all of its sequence. The event is the one `FocusResolution` centres (an edit's original); an
    /// event not placed in the room reads no rows, and the model then asks DC to place it (`PaginationDemand.focus`).
    private func around(_ focus: FocusPosition, count: Int64, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> [TimelineRow] {
        let older = count / 2
        let before = try snapshot.query(WindowRowsQuery.before, Parameters(focus.sequence, focus.order, older)).reversed()
        let fromFocus = try snapshot.query(WindowRowsQuery.from, Parameters(focus.sequence, focus.order, count - older))
        return Array(before) + fromFocus
    }

    /// The window a conversation with unread messages opens on: `readAbove` read rows before its first unread message,
    /// then that message and the rows after it, so the New line sits near the window's top and the unread messages fill
    /// the rest.
    private func fromFirstUnread(_ position: FocusPosition, count: Int64, in snapshot: borrowing ReadTransaction) throws(StoreFailure)
        -> [TimelineRow]
    {
        let upTo = try snapshot.query(WindowRowsQuery.before, Parameters(position.sequence, position.order, Self.readAbove)).reversed()
        let from = try snapshot.query(WindowRowsQuery.from, Parameters(position.sequence, position.order, count - Int64(upTo.count)))
        return Array(upTo) + from
    }

    /// The read rows a window opened at the read position holds above it: context for the first unread message.
    static let readAbove: Int64 = 20

    /// Whether the window's rows are of the main sequence (an empty window counts as main): the read marker's key is a
    /// main-sequence key, comparable with no island's keys, so an island window shows no marker.
    private static func isMain(_ rows: [TimelineRow], main: SequencePosition) -> Bool {
        rows.first.map { $0.cursor.sequence == main.sequence } ?? true
    }

    /// Whether the window's newest row is the main sequence's newest item, and what kind of live end it is.
    private static func liveEdge(of rows: [TimelineRow], main: SequencePosition) -> LiveEdgeState {
        guard let newest = rows.last, newest.cursor.sequence == main.sequence, newest.cursor.order == main.order else {
            return .notAtLiveEnd
        }
        if case .gap(let gap) = newest.content {
            return .gapAtEnd(gap.id)
        }
        switch main.live {
        case .continuous: return .continuous
        case .sealed: return .sealed
        }
    }

    /// Only discard a decoded, unedited plain message with no possible gallery content. Every
    /// ambiguous case (including encrypted events, edits and removals) follows the full reader.
    private static func omitsFromGallery(
        _ row: TimelineRow, includingLinks: Bool, edits: Set<EventNid>
    ) -> Bool {
        guard case .event(let event) = row.content, event.type.rawValue == "m.room.message", event.redaction == .none, !edits.contains(event.nid),
            let document = try? JSONDocument.parse(event.raw), let content = try? document.root.member("content"),
            let message = try? RoomMessageContent(json: content)
        else { return false }
        switch message.kind {
        case .text(let text), .notice(let text), .emote(let text):
            return !includingLinks || (text.formatted == nil && !Self.possibleLink(in: message.body))
        case .audio, .file, .video, .image, .location, .serverNotice, .keyVerificationRequest, .unknown: return false
        }
    }

    /// A URL needs a colon or dot followed by a non-space (LinkScanner). Sentence endings
    /// do not qualify. Use the decoded body because the punctuation can be escaped in JSON.
    private static func possibleLink(in body: String) -> Bool {
        var punctuation = false
        for byte in body.utf8 {
            if punctuation, byte > UInt8(ascii: " ") { return true }
            punctuation = byte == UInt8(ascii: ":") || byte == UInt8(ascii: ".")
        }
        return false
    }

    /// The content of one main-sequence row.
    private func content(
        of row: TimelineRow, room: RoomId, names: inout SenderNames, depth: ReadDepth, clear: ClearArrivalRoom,
        plain: Set<EventNid> = [], in snapshot: borrowing ReadTransaction
    ) throws(StoreFailure) -> SourceContent {
        switch row.content {
        case .gap(let gap):
            return .gap(.room(gap.id), gap.fill)
        case .boundary(let boundary):
            return .boundary(boundary)
        case .event(let event):
            let columns = EventColumns(
                id: event.id, sender: event.sender, type: event.type, timestamp: event.originTimestamp, decode: event.decode,
                redaction: event.redaction, raw: event.raw)
            let read = try SourceEventReader(room: room, own: own, clear: clear, names: names)
                .read(columns, nid: event.nid, depth: depth, plainMain: plain.contains(event.nid), in: snapshot)
            names = read.names
            return .event(read.event)
        }
    }
}

/// The columns of an event row, from a main window or a thread.
nonisolated struct EventColumns: Sendable {
    /// The event ID.
    let id: EventId
    /// The sender.
    let sender: UserId
    /// The outer type.
    let type: EventType
    /// `origin_server_ts`.
    let timestamp: ServerInstant
    /// How far it decoded.
    let decode: DecodeOutcome
    /// Whether it is redacted.
    let redaction: RedactionState
    /// The bytes.
    let raw: [UInt8]
}

extension ThreadEventColumns {
    /// The common event columns.
    nonisolated var event: EventColumns {
        EventColumns(id: id, sender: sender, type: type, timestamp: originTimestamp, decode: decode, redaction: redaction, raw: raw)
    }
}

/// Sender names and pictures read once per page.
nonisolated struct SenderNames {
    /// The names read so far.
    private var known: [UserId: MemberNameLookup] = [:]
    /// The sender lines' asides read so far; a sender without one is remembered as `nil`.
    private var asides: [UserId: PersonAside?] = [:]
    /// The pictures read so far; a member without one is remembered as `nil`.
    private var pictures: [UserId: MxcUri?] = [:]

    /// The picture of `user` in `room`, read at most once per page.
    mutating func avatar(of user: UserId, in room: RoomId, snapshot: borrowing ReadTransaction) throws(StoreFailure) -> MxcUri? {
        if let picture = pictures[user] {
            return picture
        }
        let picture = try RoomSummaryRead.memberAvatar(of: user, in: room, snapshot: snapshot)
        pictures[user] = .some(picture)
        return picture
    }

    /// The name of `user` in `room`, read at most once per page. A person who left, was removed or was banned has no
    /// display name in the room's state now, so the room names them by their bare user ID; their rows take the last
    /// name their member events carry instead (`DepartedMemberName`), the name their join and leave lines read.
    mutating func name(of user: UserId, in room: RoomId, snapshot: borrowing ReadTransaction) throws(StoreFailure) -> MemberNameLookup {
        if let name = known[user] {
            return name
        }
        let name = try named(user, in: room, read: RoomSummaryRead.memberName(of: user, in: room, snapshot: snapshot), snapshot: snapshot)
        known[user] = name
        return name
    }

    /// What `user`'s sender line shows dimmed beside their name in `room` (`PersonAsides.inConversation`), read at most
    /// once per page.
    mutating func aside(of user: UserId, in room: RoomId, own: UserId, snapshot: borrowing ReadTransaction) throws(StoreFailure) -> PersonAside? {
        if let aside = asides[user] {
            return aside
        }
        let aside = try PersonAsides.inConversation(of: user, in: room, own: own, store: snapshot)
        asides[user] = .some(aside)
        return aside
    }

    /// `read`, or for a person the room names by their bare user ID, the last name their member events carry.
    private func named(_ user: UserId, in room: RoomId, read: MemberNameLookup, snapshot: borrowing ReadTransaction) throws(StoreFailure)
        -> MemberNameLookup
    {
        var name = read
        let bare: Bool =
            switch name {
            case .named(let named): named == UserText(user.rawValue)
            case .notNamed: true
            }
        if bare, let departed = try DepartedMemberName.read(of: user, in: room, snapshot: snapshot) {
            name = .named(departed)
        }
        return name
    }
}

/// Reads one event's relations, decryption, authenticity, reply target and sender name.
nonisolated struct SourceEventReader {
    /// The event's room.
    let room: RoomId
    /// This device of the account, whose trust decides each decrypted event's authenticity (EI 1.23).
    let own: OwnDevice
    /// What this Mac knows of the room's encryption, which decides whether a message in clear is marked (`ClearArrival`).
    let clear: ClearArrivalRoom
    /// The page's sender names so far.
    var names: SenderNames

    /// The event of `columns` with everything the snapshot knows about it, the event it replies to included, and
    /// whether `highlights` (the room's push decision) marks it.
    func read(_ columns: EventColumns, nid: EventNid, highlights: EventHighlights, in snapshot: borrowing ReadTransaction) throws(StoreFailure)
        -> SourceEventRead
    {
        try read(columns, nid: nid, depth: .row(highlights), in: snapshot)
    }

    /// What the snapshot holds of `event`, referred to by a row of this room (DC 8.5, 8.6, 8.8): the stored event as a
    /// quote reads it, only that its sender is blocked (the timeline hides the row, so the quote shows none of it), or
    /// where its fetch stands in `event_fetch`.
    /// With `reactions`, the event's reaction groups are read too, as a pinned message shows them.
    func referenced(_ event: EventId, reactions: Bool = false, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> ReferencedRead {
        switch try KnownFetch.read(event, in: room, snapshot) {
        case .stored(let loaded):
            guard let row = try snapshot.query(ReferencedEventQuery.byNid, loaded.nid.value).first else {
                return ReferencedRead(source: .missing(.fetching), names: names)
            }
            guard !row.blocked else {
                return ReferencedRead(source: .blocked, names: names)
            }
            let read = try read(row.columns(of: event), nid: loaded.nid, depth: reactions ? .pinned : .referenced, in: snapshot)
            return ReferencedRead(source: .stored(read.event), names: read.names)
        case .remembered(.notFound): return ReferencedRead(source: .missing(.notFound), names: names)
        case .remembered(.forbidden): return ReferencedRead(source: .missing(.forbidden), names: names)
        case .remembered(.failing): return ReferencedRead(source: .missing(.unavailable), names: names)
        case .unknown: return ReferencedRead(source: .missing(.fetching), names: names)
        }
    }

    /// The event of `columns`; a row's event follows its reply target once, a referenced event follows nothing and
    /// reads no reactions, thread summary or highlight, which a quote does not show.
    fileprivate func read(
        _ columns: EventColumns, nid: EventNid, depth: ReadDepth, plainMain: Bool = false, in snapshot: borrowing ReadTransaction
    ) throws(StoreFailure) -> SourceEventRead {
        var names = names
        let senderName = try names.name(of: columns.sender, in: room, snapshot: snapshot)
        let decryption = try decryption(of: columns, nid: nid, in: snapshot)
        let relational = Self.carriesRelations(columns, decryption: decryption.source)
        let (relation, rooting) = Self.cleartextRelation(of: columns)
        var reply = ReplySource.none
        if case .row = depth, relational, Self.isReadable(decryption.source), let target = relation.flatMap(Self.replyTarget) {
            let referenced = try SourceEventReader(room: room, own: own, clear: clear, names: names).referenced(target, in: snapshot)
            names = referenced.names
            reply = .to(target, referenced.source)
        }
        let memberSubject = try Self.memberSubject(of: columns, room: room, names: &names, in: snapshot)
        let replacement = try Self.replacement(of: columns, relation: relation, in: snapshot)
        let authenticity = try clearAuthenticity(
            of: columns, nid: nid, decryption: decryption, relation: relation, replacement: replacement, in: snapshot)
        let rowRelations = relational && depth.isRow
        let highlight: PushHighlight
        switch depth {
        case .row(let highlights):
            let candidate = HighlightCandidate(
                nid: nid, sender: columns.sender, type: columns.type, redaction: columns.redaction, decode: columns.decode, raw: columns.raw)
            highlight = try highlights.highlight(of: candidate, in: snapshot) == .highlighted ? .highlighted : .notHighlighted
        case .referenced, .pinned:
            highlight = .notHighlighted
        }
        var ignoredRing: IgnoredRingReason?
        if Self.isCallInvite(columns, decryption: decryption.source) {
            ignoredRing = try IgnoredRings.reason(of: nid, in: snapshot)
        }
        // A removed root keeps its thread: its removal row keeps the replies bar, the only way into the replies the
        // conversation hides (DESIGN.md 3.9, "Root removed").
        let removedRow = depth.isRow && columns.redaction != .none
        let thread = !plainMain && (rowRelations || removedRow) ? try RelationsRead.threadSummary(of: nid, in: snapshot) : .noReplies
        var repliers: ThreadRepliers?
        if case .summary = thread {
            repliers = try ThreadRepliersRead.repliers(of: nid.value, in: room, names: &names, snapshot: snapshot)
        }
        let edited = !plainMain && relational ? try edit(of: nid, in: snapshot) : (source: EditSource.unedited, at: nil)
        let readReactions = !plainMain && (rowRelations || (relational && depth.readsReactions))
        var event = SourceEvent(
            id: columns.id, sender: columns.sender, senderName: senderName, type: columns.type, timestamp: columns.timestamp,
            decode: columns.decode, redaction: columns.redaction, raw: columns.raw, decryption: decryption.source,
            edit: edited.source,
            reactions: readReactions ? try RelationsRead.reactions(on: nid, in: snapshot) : [],
            thread: thread,
            assignment: plainMain ? .main : try RelationsRead.threadAssignment(of: nid, in: snapshot), reply: reply,
            replacement: replacement, authenticity: authenticity,
            highlight: highlight, memberSubject: memberSubject, ignoredRing: ignoredRing, pendingRedaction: .none,
            rooting: rooting, repliers: repliers,
            keywords: highlight == .highlighted ? depth.keywords : .none,
            senderAvatar: try names.avatar(of: columns.sender, in: room, snapshot: snapshot))
        event.senderAside = try names.aside(of: columns.sender, in: room, own: own.user, snapshot: snapshot)
        event.editedAt = edited.at
        if depth.isRow, columns.sender == own.user {
            event.sentAs = try SentTransactions.transaction(of: nid, in: snapshot)
        }
        if columns.redaction != .none, try RelationsRead.changedAnother(nid, in: snapshot) {
            event.removedRelation = .changedAnother
        }
        if rowRelations, !event.reactions.isEmpty {
            event.reactors = try ReactorsRead.reactors(of: nid.value, except: own.user, in: room, names: &names, snapshot: snapshot)
        }
        if depth.isRow, columns.redaction == .none, Self.isPollStart(columns, decryption: decryption.source) {
            let power = try RoomFacts(account: own.user).capabilities(of: room, in: snapshot).powerReading
            event.poll = try PollFold(ownUser: own.user, plaintext: DecryptedRelationPlaintext()).tally(of: columns.id, in: snapshot, power: power)
            if case .tally(let tally)? = event.poll {
                event.pollFaces = try PollVotersRead.faces(of: tally, in: room, names: &names, snapshot: snapshot)
            }
        }
        if depth.isRow, columns.redaction == .none, case .request(let to) = Self.verificationRequest(of: columns, decryption: decryption.source) {
            let read = try VerificationRequestLines.read(of: columns.id, sender: columns.sender, to: to, own: own, in: snapshot)
            let peer: UserText =
                switch try names.name(of: read.peer, in: room, snapshot: snapshot) {
                case .named(let named): named
                case .notNamed: UserText(read.peer.rawValue)
                }
            event.verification = VerificationRequestLine(direction: read.direction, peer: peer, outcome: read.outcome)
        }
        return SourceEventRead(event: event, names: names)
    }

    /// Whether the event is a poll start, in either spelling (MSC3381), in the clear or decrypted.
    private static func isPollStart(_ columns: EventColumns, decryption: DecryptionSource) -> Bool {
        let type: String
        switch decryption {
        case .notEncrypted: type = columns.type.rawValue
        case .decrypted(let contents): type = contents.type.rawValue
        case .undecryptable, .pending, .defective: return false
        }
        return type == "m.poll.start" || type == "org.matrix.msc3381.poll.start"
    }

    /// Whether the event is an in-room verification request (an `m.room.message` of `msgtype`
    /// `m.key.verification.request`, in the clear or decrypted), and whom it asks.
    private static func verificationRequest(of columns: EventColumns, decryption: DecryptionSource) -> VerificationRequestLines.RequestContent {
        switch decryption {
        case .notEncrypted:
            guard columns.type.rawValue == "m.room.message", let document = try? JSONDocument.parse(columns.raw),
                let content = try? document.root.member("content")
            else {
                return .notARequest
            }
            return VerificationRequestLines.requestTarget(of: content.raw.bytes)
        case .decrypted(let contents):
            guard contents.type.rawValue == "m.room.message" else {
                return .notARequest
            }
            return VerificationRequestLines.requestTarget(of: contents.content.bytes)
        case .undecryptable, .pending, .defective:
            return .notARequest
        }
    }

    /// Whether the event is an `m.call.invite`, clear or decrypted, that is not redacted.
    private static func isCallInvite(_ columns: EventColumns, decryption: DecryptionSource) -> Bool {
        guard columns.redaction == .none else {
            return false
        }
        switch decryption {
        case .notEncrypted: return columns.type.rawValue == "m.call.invite"
        case .decrypted(let contents): return contents.type.rawValue == "m.call.invite"
        case .undecryptable, .pending, .defective: return false
        }
    }

    /// The authenticity of the event of `columns`, with the "Not encrypted" mark when it is a message that arrived in clear
    /// in a room this Mac knows to be encrypted (`ClearArrival`): after the room's encryption event, where this Mac cannot
    /// tell, or as a reply or an edit to an encrypted message wherever it stands. An edit the relations index refused
    /// (an edit in clear of an encrypted message never applies: its type differs) says the edit was ignored.
    private func clearAuthenticity(
        of columns: EventColumns, nid: EventNid, decryption: DecryptionRead, relation: RelatesToContent?, replacement: ReplacementRelation,
        in snapshot: borrowing ReadTransaction
    ) throws(StoreFailure) -> AuthenticityMark {
        guard case .notEncrypted = decryption.source, columns.redaction == .none, clear.isEncrypted else {
            return decryption.authenticity
        }
        let stateKey: ClearArrivalStateKey = StateEnvelope(columns.raw).stateKey == nil ? .absent : .present
        let target = relation?.relationType == .replace ? relation?.eventId : relation.flatMap(Self.replyTarget)
        let related = try ClearArrival.relation(to: target, in: snapshot)
        guard try clear.marks(nid, type: columns.type.rawValue, stateKey: stateKey, relation: related, in: snapshot) else {
            return decryption.authenticity
        }
        if case .ignored = replacement {
            return .sentInClear(.ignoredEdit)
        }
        return .sentInClear(.message)
    }

    /// The `m.relates_to` of the event's clear content: an encrypted event's relation is its cleartext copy, and a copy
    /// inside the payload is ignored (spec "Forming relationships between events", EI S7: EI removes it from the
    /// stored payload).
    /// Read thread eligibility from that same JSON tree. Any rel_type, even one we cannot decode,
    /// excludes a root. A rich reply alone can root a thread (`threading.md` 14 to 18).
    private static func cleartextRelation(of columns: EventColumns) -> (RelatesToContent?, ThreadRooting) {
        guard let document = try? JSONDocument.parse(columns.raw), let content = try? document.root.member("content") else {
            return (nil, .related)
        }
        guard let relation = try? content.member("m.relates_to") else {
            return (nil, .mayRoot)
        }
        let rooting: ThreadRooting = (try? relation.member("rel_type")) == nil ? .mayRoot : .related
        return (try? RelatesToContent(json: relation), rooting)
    }

    /// Whether the event is an edit and whether the relations index accepts it (DC 8.2): an edit whose validity is still
    /// open (its original not stored, its payload not decrypted, not indexed yet) folds like a valid one, so it never
    /// flashes as a row; one the index refused shows as its own message.
    private static func replacement(of columns: EventColumns, relation: RelatesToContent?, in snapshot: borrowing ReadTransaction)
        throws(StoreFailure) -> ReplacementRelation
    {
        guard relation?.relationType == .replace else {
            return .notAnEdit
        }
        guard case .relation(let stored) = try RelationsRead.relation(of: columns.id, in: snapshot) else {
            return .folded
        }
        switch stored.validity {
        case .valid, .pendingDecryption, .redacted, .invalid(.targetNotStored): return .folded
        case .invalid(let reason): return .ignored(reason)
        }
    }

    /// The member an `m.room.member` event is about, with the room's name for them.
    private static func memberSubject(
        of columns: EventColumns, room: RoomId, names: inout SenderNames, in snapshot: borrowing ReadTransaction
    ) throws(StoreFailure) -> MemberSubject {
        guard columns.type.rawValue == "m.room.member", let document = try? JSONDocument.parse(columns.raw),
            let key = try? document.root.member("state_key"), let text = try? key.string(), let subject = try? UserId(text)
        else {
            return .notMembership
        }
        return .member(subject, try names.name(of: subject, in: room, snapshot: snapshot))
    }

    /// Whether the event's content can be read, so its row can show a quote: a placeholder row never does.
    private static func isReadable(_ decryption: DecryptionSource) -> Bool {
        switch decryption {
        case .notEncrypted, .decrypted: true
        case .undecryptable, .pending, .defective: false
        }
    }

    /// The reply target a relation names, unless it is a thread's fallback for clients without threads: a thread
    /// relation whose `is_falling_back` is `false` or absent is a reply within the thread (`threading.md` 119 to 124).
    private static func replyTarget(of relation: RelatesToContent) -> EventId? {
        if relation.relationType == .thread, relation.isFallingBack == true {
            return nil
        }
        return relation.inReplyTo?.eventId
    }

    /// The types whose rows show reactions, a thread, a reply and an edit: messages, stickers and a poll's start in both
    /// spellings (MSC3381; most clients, Fabric too, send the unstable one).
    private static let relationalTypes: Set<String> = ["m.room.message", "m.sticker", "m.poll.start", "org.matrix.msc3381.poll.start"]

    /// Whether an event can carry edits, reactions and a thread: a message-like event that is not redacted.

    private static func carriesRelations(_ columns: EventColumns, decryption: DecryptionSource) -> Bool {
        guard columns.redaction == .none else {
            return false
        }
        switch decryption {
        case .notEncrypted: return relationalTypes.contains(columns.type.rawValue)
        case .decrypted(let contents): return relationalTypes.contains(contents.type.rawValue)
        case .undecryptable, .pending, .defective: return true
        }
    }

    /// The decryption of an encrypted event and the authenticity of its session.
    private func decryption(of columns: EventColumns, nid: EventNid, in snapshot: borrowing ReadTransaction) throws(StoreFailure)
        -> DecryptionRead
    {
        guard columns.type.rawValue == "m.room.encrypted", columns.redaction == .none else {
            return DecryptionRead(source: .notEncrypted, authenticity: .notEncrypted)
        }
        switch try DecryptedPayloadReader().read(nid, in: snapshot) {
        case .decrypted(let decrypted):
            guard let contents = try? decrypted.payload.contents() else {
                return DecryptionRead(source: .defective, authenticity: .notEncrypted)
            }
            let authenticity = try TrustReader(device: own).authenticity(of: decrypted, sentBy: columns.sender, in: snapshot)
            return DecryptionRead(source: .decrypted(contents), authenticity: .decrypted(authenticity))
        case .undecryptable(let reason):
            return DecryptionRead(source: .undecryptable(reason), authenticity: .notEncrypted)
        case .noRecord:
            return DecryptionRead(source: .pending, authenticity: .notEncrypted)
        }
    }

    /// The account's edit of an event on its way, else its confirmed edit, with its content, authenticity and time.
    private func edit(of event: EventNid, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> (source: EditSource, at: ServerInstant?) {
        guard case .computed(let effective) = try RelationsRead.effectiveContent(of: event, in: snapshot) else {
            return (.unedited, nil)
        }
        if case .queued(let transaction) = effective.queuedEdit, let content = try OutgoingEditEcho.content(of: transaction, in: snapshot) {
            return (.edited(.clear(EditEnvelope(raw: Array(#"{"content":"#.utf8) + content + Array("}".utf8)))), nil)
        }
        guard case .edited(let editing) = effective.edit, case .interned(let reference) = try snapshot.lookup(editing),
            let envelope = try snapshot.query(ReferencedEventQuery.byNid, reference.nid.value).first
        else {
            return (.unedited, nil)
        }
        guard envelope.envelope.type.rawValue == "m.room.encrypted" else {
            return (.edited(.clear(EditEnvelope(raw: envelope.envelope.raw))), envelope.timestamp)
        }
        guard case .decrypted(let decrypted) = try DecryptedPayloadReader().read(reference.nid, in: snapshot),
            let contents = try? decrypted.payload.contents()
        else {
            return (.edited(.notDecrypted), envelope.timestamp)
        }
        let authenticity = try TrustReader(device: own).authenticity(of: decrypted, sentBy: envelope.sender, in: snapshot)
        return (.edited(.decrypted(contents, authenticity)), envelope.timestamp)
    }
}

/// An event's decryption with the authenticity of its session.
nonisolated private struct DecryptionRead {
    /// The decryption.
    let source: DecryptionSource
    /// The authenticity: `notEncrypted` for a clear event and for one with no readable payload, whose row shows no
    /// content to trust.
    let authenticity: AuthenticityMark
}

/// How far a read follows an event's references.
nonisolated fileprivate enum ReadDepth {
    /// A row's event: its reactions, thread, reply target and highlight under the room's push decision.
    case row(EventHighlights)
    /// An event a row refers to: its own content only.
    case referenced
    /// A pinned message: its own content and its reactions.
    case pinned

    /// Whether this is a row's own event.
    var isRow: Bool {
        switch self {
        case .row: true
        case .referenced, .pinned: false
        }
    }

    /// Whether the event's reactions are read.
    var readsReactions: Bool {
        switch self {
        case .row, .pinned: true
        case .referenced: false
        }
    }

    /// The keyword rules a row's highlighted event marks the words of; none for a referenced event.
    var keywords: KeywordHighlights {
        switch self {
        case .row(let highlights): highlights.keywords
        case .referenced, .pinned: .none
        }
    }
}

/// A referenced event read with the page's names after it.
nonisolated struct ReferencedRead {
    /// What the snapshot holds of it.
    let source: ReferencedSource
    /// The sender names, including its sender's.
    let names: SenderNames
}

/// An event read with the page's names after it.
nonisolated struct SourceEventRead {
    /// The event.
    let event: SourceEvent
    /// The sender names, including this event's sender.
    let names: SenderNames
}

/// What a page marks on its rows' events from the room's other state, read in the page's snapshot: the redactions on their
/// way (CR-W14-20) and the room's pinned list (DESIGN.md 3.8.5).
nonisolated private struct RowMarks {
    /// The redactions queued or sending, by the event they redact.
    let redactions: [EventId: PendingRedaction]
    /// The reactions, edits and deletions held for want of a connection, by the event they belong to.
    let held: [EventId: HeldRelation]
    /// The events the room's `m.room.pinned_events` names.
    let pinned: Set<EventId>
    /// Who sent that list.
    var pinner = Pinner.unknown
}
