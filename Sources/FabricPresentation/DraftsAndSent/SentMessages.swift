package import FabricCore
package import FabricE2EE
package import FabricStore
package import FabricSync
package import Foundation
internal import Observation

/// The Sent tab of the Drafts & sent page (DESIGN.md 3.4.3, Slack's Drafts & sent view): the messages the account sent,
/// in every room it is in, the newest first, each with the conversation it went to and, for a thread reply, its thread's
/// root. It reads the store 50 messages at a time and grows the page when the list's end is near; any commit that may
/// add, change or remove one of them reads it again.
///
/// ```swift
/// let sent = SentMessagesModel(own: device, reader: surface.readers, feed: surface.feed, scheduler: scheduler, formatter: formatter)
/// sent.loadMore()   // the list's end is near
/// ```
package final class SentMessagesModel: Observable {
    /// The messages a page grows by.
    package static let pageRows = 50

    private let query: LiveQuery<SentMessagesDefinition>
    /// Observation bookkeeping.
    private let registrar = ObservationRegistrar()
    /// What the list shows.
    private var stored: SentMessagesContent = .loading

    /// The messages `own`'s account sent.
    package init(
        own: OwnDevice, reader: any SnapshotReading, feed: ChangeFeed, scheduler: any FrameScheduling, formatter: TimeFormatter,
        restoringRows: PageRows? = nil
    ) {
        query = LiveQuery(
            definition: SentMessagesDefinition(own: own),
            parameters: SentMessagesParameters(rows: restoringRows ?? PageRows(clamping: Self.pageRows), formatter: formatter),
            reader: reader, feed: feed, scheduler: scheduler)
        query.start(readImmediately: true) { [weak self] application in
            self?.applied(application)
        }
    }

    /// A return to Sent can reuse the displayed data without retaining its table,
    /// pictures, or draft observers. Leave deep history to the normal restoration path.
    package func holdForReopening() -> Bool {
        guard case .loaded = stored, requestedRows.value <= 2 * Self.pageRows else { return false }
        return query.holdCurrentOutput()
    }

    /// The subscription remains live while hidden. Never mount an answer that
    /// predates a relevant change, even if the listener hasn't processed it yet.
    package func reopen() {
        if !query.openPrepared() { stored = .loading }
    }

    /// The next visit can read far enough to reach the same row in its first frame.
    package var requestedRows: PageRows { query.parameters.rows }

    /// What the list shows.
    package var content: SentMessagesContent {
        registrar.access(self, keyPath: \.content)
        return stored
    }

    /// The query's counts (tests wait for an application).
    package var statistics: LiveQueryStatistics {
        query.statistics
    }

    /// The list's end is near: the next page, while the store holds more.
    package func loadMore() {
        guard let output = stored.displayed, output.more == .available else {
            return
        }
        let current = query.parameters
        query.update(SentMessagesParameters(rows: current.rows.growing(by: Self.pageRows), formatter: current.formatter))
    }

    /// Reads again after a failure.
    package func retry() {
        query.refresh()
    }

    /// Takes one application, keeping the messages shown when a later read fails.
    private func applied(_ application: QueryApplication<SentMessagesOutput>) {
        let next = stored.applying(application)
        registrar.withMutation(of: self, keyPath: \.content) {
            stored = next
        }
    }
}

/// What the Sent tab shows.
package typealias SentMessagesContent = QueryContent<SentMessagesOutput>

/// The page of messages and the formatter of their times.
nonisolated package struct SentMessagesParameters: Sendable, Equatable {
    /// How many messages to read.
    package let rows: PageRows
    /// The formatter of times and days.
    package let formatter: TimeFormatter

    /// Parameters from their parts.
    package init(rows: PageRows, formatter: TimeFormatter) {
        self.rows = rows
        self.formatter = formatter
    }
}

/// One snapshot's messages.
nonisolated package struct SentMessagesPage: Sendable {
    /// The messages, newest first.
    let rows: [SentMessageRead]
    /// Whether the store holds more.
    let more: PageMore
}

/// One message with what the snapshot holds of it and its conversation.
nonisolated struct SentMessageRead: Sendable {
    let event: EventId
    /// Its conversation.
    let room: RoomId
    /// Its thread's root, for a thread reply.
    let root: EventId?
    /// When the server received it.
    let time: ServerInstant
    /// What a quote reads of it.
    let source: ReferencedSource
    /// The conversation it went to.
    let destination: ConversationDestination
    /// Whether the conversation is the server-notices room.
    let serverNotices: ServerNoticeRoom
}

/// What the Sent tab lists.
nonisolated package struct SentMessagesOutput: Sendable {
    /// The messages, newest first.
    package let items: [SentMessage]
    /// Whether the store holds more.
    package let more: PageMore
}

/// One sent message as the Sent tab shows it.
nonisolated package struct SentMessage: Sendable, Identifiable, Equatable {
    package let id: EventId
    /// Its conversation.
    package let room: RoomId
    /// Its thread's root, for a thread reply.
    package let root: EventId?
    /// When the server received it.
    package let time: ServerInstant
    /// Its time of day, formatted.
    package let timeText: String
    /// The local day it was sent on, when the calendar names one.
    package let day: DayStamp?
    /// The conversation it went to.
    package let destination: ConversationDestination
    /// The message as a timeline row shows it.
    package let event: ReferencedEvent

    package init(
        id: EventId, room: RoomId, root: EventId?, time: ServerInstant, timeText: String, day: DayStamp?, destination: ConversationDestination,
        event: ReferencedEvent
    ) {
        self.id = id
        self.room = room
        self.root = root
        self.time = time
        self.timeText = timeText
        self.day = day
        self.destination = destination
        self.event = event
    }
}

/// The messages of one local day, under that day's divider.
nonisolated package struct SentDay: Sendable, Equatable {
    /// The day; nil when the calendar names none.
    package let day: DayStamp?
    /// The day's messages, newest first.
    package let messages: [SentMessage]

    /// Consecutive messages of the same day together, in the order given (newest first).
    package static func group(_ messages: [SentMessage]) -> [SentDay] {
        var days: [SentDay] = []
        for message in messages {
            if let last = days.last, last.day == message.day {
                days[days.count - 1] = SentDay(day: last.day, messages: last.messages + [message])
            } else {
                days.append(SentDay(day: message.day, messages: [message]))
            }
        }
        return days
    }
}

/// The conversation a draft or a sent message is for, as its row names and draws it: a person's name and picture for a
/// one-to-one conversation, the room's name with its hash or padlock otherwise.
nonisolated package struct ConversationDestination: Sendable, Equatable {
    package let room: RoomId
    /// Its name as the row says it.
    package let title: RoomTitle
    /// A person's conversation or a room, with its access.
    package let mark: ConversationMark
    /// The one other person of a one-to-one conversation.
    package let person: UserId?
    /// That person's picture.
    package let personAvatar: MxcUri?

    package init(room: RoomId, title: RoomTitle, mark: ConversationMark, person: UserId?, personAvatar: MxcUri?) {
        self.room = room
        self.title = title
        self.mark = mark
        self.person = person
        self.personAvatar = personAvatar
    }

    /// `room` as the snapshot knows it, by the rule the sidebar draws conversations with (`ConversationFaces`).
    package static func read(_ room: RoomId, own: UserId, locale: Locale, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> ConversationDestination {
        let facts = RoomFacts(account: own)
        let access = RoomAccessGlyph(joinRule: try facts.joinRule(of: room, in: snapshot))
        guard case .summarised(let summary) = try RoomSummaryRead.summary(of: room, in: snapshot) else {
            return ConversationDestination(room: room, title: .sentence(.unnamed), mark: .room(access), person: nil, personAvatar: nil)
        }
        let face = try ConversationFaces.face(of: room, own: own, summary: summary, in: snapshot)
        guard let person = face.person else {
            let mark: ConversationMark = face == .room && summary.directness != .direct ? .room(access) : .person
            return ConversationDestination(room: room, title: RoomTitle(summary.displayName, locale: locale), mark: mark, person: nil, personAvatar: nil)
        }
        let title: RoomTitle =
            switch try RoomSummaryRead.memberName(of: person, in: room, snapshot: snapshot) {
            case .named(let name): .plain(name)
            case .notNamed: .plain(UserText(person.rawValue))
            }
        let avatar = try RoomSummaryRead.memberAvatar(of: person, in: room, snapshot: snapshot)
        return ConversationDestination(room: room, title: title, mark: .person, person: person, personAvatar: avatar)
    }
}

/// Destination and parent of a reply in Drafts. Use the same local events and device
/// trust as the timeline. Listing a draft must never cause a history fetch.
nonisolated package struct DraftDestination: Sendable {
    package let destination: ConversationDestination
    package let parent: ReferencedEvent?
    package let repliesToDeletedParent: ThreadReplyCount?
    package let standing: RoomStanding

    /// Recheck the same rules as the live composer before submitting text or a file.
    package static func standing(
        _ key: TimelineKey, own: OwnDevice, capabilities: AccountCapabilities, reader: any SnapshotReading
    ) async -> RoomStanding {
        guard key.account == own.account else { return .other }
        let parameters = RoomStandingParameters(room: key.room, own: own.user, capabilities: capabilities)
        return (try? await reader.read { snapshot throws(StoreFailure) in
            try RoomStandingDefinition().read(parameters, in: snapshot)
        }.value) ?? .other
    }

    package static func read(
        _ keys: [TimelineKey], own: OwnDevice, capabilities: AccountCapabilities, formatter: TimeFormatter, reader: any SnapshotReading
    ) async throws(StoreFailure) -> [TimelineKey: Self] {
        guard !keys.isEmpty else { return [:] }
        return try await reader.read { snapshot throws(StoreFailure) in
            var rooms = MessageRooms(own: own)
            var destinations: [RoomId: (ConversationDestination, RoomStanding)] = [:]
            var results: [TimelineKey: Self] = [:]
            for key in keys where key.account == own.account {
                if destinations[key.room] == nil {
                    let destination = try ConversationDestination.read(key.room, own: own.user, locale: formatter.locale, in: snapshot)
                    let parameters = RoomStandingParameters(room: key.room, own: own.user, capabilities: capabilities)
                    destinations[key.room] = (destination, try RoomStandingDefinition().read(parameters, in: snapshot))
                }
                guard let (destination, standing) = destinations[key.room] else { continue }
                var parent: ReferencedEvent?
                var replies: ThreadReplyCount?
                if standing == .joined, case .thread(let root) = key.thread, let room = try rooms.room(key.room, in: snapshot) {
                    let classifier = EventClassifier(account: own.user, thread: .main, serverNotices: room.notices, formatter: formatter)
                    parent = classifier.referenced(try room.events.referenced(root, in: snapshot))
                    if case .shown(.redacted) = parent, case .summary(let summary) = try RelationsRead.threadSummary(of: root, in: snapshot) {
                        replies = summary.replies
                    }
                }
                results[key] = Self(destination: destination, parent: parent, repliesToDeletedParent: replies, standing: standing)
            }
            return results
        }.value
    }
}

/// The Sent tab's live query: the account's messages across its rooms, then what each row shows.
nonisolated struct SentMessagesDefinition: LiveQueryDefinition {
    /// This device of the account: its user is the sender, the device decides the authenticity of decrypted messages.
    let own: OwnDevice

    /// New and fetched messages, their decryption, edits and redactions, and the conversations' names and lists.
    var interest: Set<InputKind> {
        [.timeline, .decryption, .relations, .redactions, .summary, .membership, .roomListOrder, .roomState, .trust]
    }

    /// Any change of those inputs, wherever it is marked: the messages span every conversation.
    func touches(_ changes: DirtySet, parameters: SentMessagesParameters) -> Bool {
        ChangeMatch.touches(changes, kinds: interest)
    }

    /// The page of messages, each with its message and conversation.
    func read(_ parameters: SentMessagesParameters, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> SentMessagesPage {
        guard case .interned(let sender) = try snapshot.lookup(own.user) else {
            return SentMessagesPage(rows: [], more: .complete)
        }
        let limit = parameters.rows.value
        let found = try snapshot.query(sentMessagesQuery, FabricStore.Parameters(sender, Int64(limit + 1)))
        var rooms = MessageRooms(own: own)
        var destinations: [RoomId: ConversationDestination] = [:]
        var rows: [SentMessageRead] = []
        for row in found.prefix(limit) {
            guard let room = try rooms.room(row.room, in: snapshot) else { continue }
            let source = try room.events.referenced(row.event, in: snapshot)
            let destination: ConversationDestination
            if let known = destinations[row.room] {
                destination = known
            } else {
                destination = try ConversationDestination.read(row.room, own: own.user, locale: parameters.formatter.locale, in: snapshot)
                destinations[row.room] = destination
            }
            rows.append(SentMessageRead(
                event: row.event, room: row.room, root: row.root, time: ServerInstant(milliseconds: row.time), source: source,
                destination: destination, serverNotices: room.notices))
        }
        return SentMessagesPage(rows: rows, more: found.count > limit ? .available : .complete)
    }

    /// The rows, each message classified as its conversation shows it; one the conversation does not show is left out.
    func build(_ page: SentMessagesPage, parameters: SentMessagesParameters, prior: SentMessagesOutput?) -> SentMessagesOutput {
        let formatter = parameters.formatter
        let items = page.rows.compactMap { row -> SentMessage? in
            let classifier = EventClassifier(
                account: own.user, thread: row.root.map { .thread(root: $0) } ?? .main, serverNotices: row.serverNotices, formatter: formatter)
            let event = classifier.referenced(row.source)
            guard case .shown = event else {
                return nil
            }
            return SentMessage(
                id: row.event, room: row.room, root: row.root, time: row.time, timeText: formatter.time(of: row.time),
                day: try? formatter.dayStamp(of: row.time), destination: row.destination, event: event)
        }
        return SentMessagesOutput(items: items, more: page.more)
    }
}

/// The account's own messages in every room it is in (the room list's rooms, not its invitations), newest first: each
/// room's own events through `event_room_sender`, leaving out state, redacted events, edits and every type but messages,
/// stickers and encrypted events, with each one's thread root.
/// Runs at every update of the account's sent messages.
/// Across the account's rooms.
/// Binds the account's user and the limit.
/// Keep the room list outside the event lookup so SQLite seeks by room and sender even without statistics.
nonisolated private let sentMessagesQuery: some StoreQuery<FabricStore.Parameters<UserNid, Int64>, SentMessageRow> = SyncModule.query(
    """
    SELECT er.event_id, rr.room_id, e.origin_ts, ro.event_id
    FROM room_list_entry AS rl
    CROSS JOIN event AS e ON e.room_nid = rl.room_nid AND e.sender_nid = ?1
    JOIN room_ref AS rr ON rr.room_nid = rl.room_nid
    JOIN event_ref AS er ON er.event_nid = e.event_nid
    LEFT JOIN event_thread AS et ON et.event_nid = e.event_nid AND et.thread = 2
    LEFT JOIN event_ref AS ro ON ro.event_nid = et.root_nid
    WHERE rl.section <> 1 AND e.state_key IS NULL AND e.redaction = 1
      AND e.type IN ('m.room.message', 'm.room.encrypted', 'm.sticker')
      AND NOT EXISTS (SELECT 1 FROM event_relation AS r WHERE r.relating_nid = e.event_nid AND r.rel_type = 1)
    ORDER BY e.origin_ts DESC, e.event_nid DESC
    LIMIT ?2
    """
)

/// One message of the sent query.
nonisolated struct SentMessageRow: SQLRowDecodable, Sendable {
    let event: EventId
    let room: RoomId
    /// Its server time in milliseconds.
    let time: Int64
    /// Its thread's root, for a thread reply.
    let root: EventId?

    /// Decodes `event_id, room_id, origin_ts, root event_id`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        guard let event = try? EventId(try row.text(0)) else {
            throw row.failure(0, .outOfRange)
        }
        guard let room = try? RoomId(try row.text(1)) else {
            throw row.failure(1, .outOfRange)
        }
        self.event = event
        self.room = room
        time = try row.int64(2)
        root = try row.optionalText(3).flatMap { try? EventId($0) }
    }
}
