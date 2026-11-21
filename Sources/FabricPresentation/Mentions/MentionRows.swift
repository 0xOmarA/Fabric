package import FabricCore
package import FabricE2EE
package import FabricNotify
internal import FabricRuntime
package import FabricStore
package import FabricSync
internal import Observation

/// The Mentions view's rows (DESIGN.md 3.5.6): `MentionsDefinition`'s highlight records, newest first, each with what
/// its row shows read in the same snapshot: the message as a quote reads it (sender, text, decryption), and its
/// conversation's name. A message the store no longer shows (redacted since, an ignored or blocked sender) leaves the
/// list, as the records' own read already drops redacted ones.
///
/// The records are this device's until the server's older mentions come in (`older`): at the list's end the view calls
/// `loadMore()`, which grows the page while the store holds more rows and otherwise asks the server for its next page of
/// mentions, page after page until one adds a mention the list lacked or the server has no more. Each page commits its
/// mentions and the live query shows them; `olderMentions` says what the server may still hold, so the list's end line
/// never presents a short list as final. It says so only once the rows show the page's commit: said earlier, the end line,
/// still on screen above rows that had not come in, asked for the next page at once, two pages for one end reached.
///
/// ```swift
/// let mentions = MentionsListModel(own: device, rooms: .every, reader: pool, feed: feed, scheduler: scheduler, formatter: formatter, older: surface.mentions)
/// mentions.loadMore()   // the list's end is on screen
/// ```
package final class MentionsListModel: Observable {
    /// The rows a page grows by.
    package static let pageRows = 60
    /// The server pages one `loadMore()` fetches at most while they add nothing new (mentions already recorded here, or
    /// of rooms outside the list).
    package static let serverPagesPerAsk = 10

    /// The live query.
    private let query: LiveQuery<MentionRowsDefinition>
    /// Where the server's older mentions are asked for.
    private let older: any OlderMentionsRequesting
    /// The server fetches.
    private let tasks: ModelTasks
    /// Observation bookkeeping.
    private let registrar = ObservationRegistrar()
    /// The rows shown.
    private var storedRows: MentionRowsContent = .loading
    /// What the server may still hold.
    private var storedOlder: OlderMentions = .notAsked
    /// What the server may still hold once the rows show the last page's commit: until then the list says it is loading,
    /// so its end line, still on screen above rows that have not come in yet, never asks for the page after it.
    private var olderAwaitingRows: (older: OlderMentions, version: StoreVersion)?

    /// The mentions of `own`'s account in `rooms`, the server's older ones asked for through `older`.
    package init(
        own: OwnDevice, rooms: HistoryRooms, reader: any SnapshotReading, feed: ChangeFeed, scheduler: any FrameScheduling, formatter: TimeFormatter,
        older: any OlderMentionsRequesting
    ) {
        tasks = ModelTasks(census: feed.census)
        self.older = older
        query = LiveQuery(
            definition: MentionRowsDefinition(own: own),
            parameters: MentionRowsParameters(
                mentions: MentionsParameters(account: own.account, rooms: rooms, rows: PageRows(clamping: Self.pageRows)), formatter: formatter),
            reader: reader, feed: feed, scheduler: scheduler)
        query.start { [weak self] application in
            self?.applied(application)
        }
    }

    /// The rows shown.
    package var content: MentionRowsContent {
        registrar.access(self, keyPath: \.content)
        return storedRows
    }

    /// What the server may still hold beyond the rows shown.
    package var olderMentions: OlderMentions {
        registrar.access(self, keyPath: \.olderMentions)
        return storedOlder
    }

    /// The tasks the model owns (tests check none outlives it).
    package var runningTasks: Int {
        tasks.count + query.runningTasks
    }

    /// Returns once every ask of the server's mentions the model started has returned (tests wait for an ask's end).
    package func olderFetchesSettled() async {
        _ = await tasks.settled()
    }

    /// The store version the shown rows were read at (tests wait for the read a commit asked for).
    package var shownVersion: ShownVersion {
        query.shownVersion
    }

    /// Retries a failed read of the local store without requesting older records from the server.
    package func retryLocalRead() {
        switch storedRows {
        case .failed, .failedKeeping: query.refresh()
        case .loading, .loaded: break
        }
    }

    /// The list's end is on screen: grows the page while the store holds more rows, and otherwise asks the server for its
    /// older mentions unless a request is running or the server has none.
    package func loadMore() {
        guard case .loaded(let output) = storedRows else {
            return
        }
        if case .available = output.more {
            let current = query.parameters
            let mentions = current.mentions
            query.update(
                MentionRowsParameters(
                    mentions: MentionsParameters(account: mentions.account, rooms: mentions.rooms, rows: mentions.rows.growing(by: Self.pageRows)),
                    formatter: current.formatter))
            return
        }
        let token: String?
        switch storedOlder {
        case .notAsked: token = nil
        case .more(let next): token = next
        case .failed(let resumeFrom): token = resumeFrom
        case .loading, .none, .unsupported: return
        }
        setOlder(.loading)
        let older = self.older
        tasks.spawn { [weak self] in
            let ended = await Self.fetchOlder(from: token, through: older)
            self?.finishOlder(ended)
        }
    }

    /// Says what the server may still hold, once the rows show the commit of the last page that added a mention.
    private func finishOlder(_ ended: FetchedOlder) {
        guard let version = ended.shownAt, !Self.shows(query.shownVersion, version) else {
            setOlder(ended.older)
            return
        }
        olderAwaitingRows = (ended.older, version)
    }

    /// Whether `shown` was read at `version` or later.
    private static func shows(_ shown: ShownVersion, _ version: StoreVersion) -> Bool {
        guard case .read(let read) = shown else {
            return false
        }
        return read >= version
    }

    /// Fetches the server's mentions from `token`, page after page until a page adds a mention, the server has no more,
    /// `serverPagesPerAsk` pages added nothing, or a request ends without a page; returns what the server may still hold,
    /// and the commit the rows must show first when the last page added a mention.
    private static func fetchOlder(from token: String?, through older: any OlderMentionsRequesting) async -> FetchedOlder {
        var token = token
        for _ in 0..<serverPagesPerAsk {
            switch await older.olderMentions(from: token) {
            case .stored(let page):
                let shownAt = page.added > 0 ? page.version : nil
                guard case .more(let next) = page.next else {
                    return FetchedOlder(older: OlderMentions.none, shownAt: shownAt)
                }
                guard page.added == 0 else {
                    return FetchedOlder(older: .more(next), shownAt: shownAt)
                }
                token = next
            case .failed(.unsupported):
                return FetchedOlder(older: .unsupported, shownAt: nil)
            case .failed, .notOwned:
                return FetchedOlder(older: .failed(resumeFrom: token), shownAt: nil)
            }
        }
        return FetchedOlder(older: token.map(OlderMentions.more) ?? .notAsked, shownAt: nil)
    }

    /// Records what the server may still hold.
    private func setOlder(_ next: OlderMentions) {
        registrar.withMutation(of: self, keyPath: \.olderMentions) {
            storedOlder = next
        }
    }

    /// Takes one application.
    private func applied(_ application: QueryApplication<MentionRowsOutput>) {
        let next: MentionRowsContent =
            switch (application, storedRows) {
            case (.output(let output, _), _): .loaded(output)
            case (.failure(let failure), .loaded(let output)), (.failure(let failure), .failedKeeping(let output, _)):
                .failedKeeping(output, failure)
            case (.failure(let failure), .loading), (.failure(let failure), .failed): .failed(failure)
            }
        registrar.withMutation(of: self, keyPath: \.content) {
            storedRows = next
        }
        if case .output(_, let version) = application, let awaiting = olderAwaitingRows, version >= awaiting.version {
            olderAwaitingRows = nil
            setOlder(awaiting.older)
        }
    }
}

/// What one ask of the server's mentions ended with.
private struct FetchedOlder: Sendable {
    /// What the server may still hold.
    let older: OlderMentions
    /// The commit of the last page that added a mention, which the rows must show before the list says `older`.
    let shownAt: StoreVersion?
}

/// The Mentions view's live query: the records, then each one's message and conversation name.
nonisolated package struct MentionRowsDefinition: LiveQueryDefinition {
    /// This device of the account: its user decides authorship, the device the authenticity of decrypted messages.
    package let own: OwnDevice
    /// The records' query.
    private let records = MentionsDefinition()

    /// A definition for `own`'s account.
    package init(own: OwnDevice) {
        self.own = own
    }

    /// The records' inputs, what a row shows of its message and conversation (decryption, edits, names), and what
    /// says whether encrypted history is still unread here (gaps, decryption, membership, the room list).
    package var interest: Set<InputKind> {
        records.interest.union([.decryption, .relations, .summary, .timeline, .trust, .membership, .roomListOrder, .roomState])
    }

    /// Any change of those inputs, wherever it is marked: the rows span every conversation of the scope.
    package func touches(_ changes: DirtySet, parameters: MentionRowsParameters) -> Bool {
        ChangeMatch.touches(changes, kinds: interest)
    }

    /// The records and, for each, its message and its conversation's name; and whether the conversations hold encrypted
    /// history this Mac cannot read yet.
    package func read(_ parameters: MentionRowsParameters, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> MentionRowsPage {
        let page = try records.read(parameters.mentions, in: snapshot)
        var rows: [MentionRowRead] = []
        var names: [RoomId: SenderNames] = [:]
        let facts = RoomFacts(account: own.user)
        var rooms: [RoomId: (RoomDisplayName?, MentionConversationMark)] = [:]
        for record in page.records {
            guard case .interned(let nid) = try snapshot.lookup(record.room) else {
                continue
            }
            let read = try SourceEventReader(
                room: record.room, own: own, clear: try ClearArrival.room(record.room, in: snapshot), names: names[record.room] ?? SenderNames()).referenced(record.event, in: snapshot)
            names[record.room] = read.names
            let room: (RoomDisplayName?, MentionConversationMark)
            if let cached = rooms[record.room] {
                room = cached
            } else {
                room = try Self.conversation(record.room, facts: facts, in: snapshot)
                rooms[record.room] = room
            }
            rows.append(MentionRowRead(
                record: record, source: read.source, roomName: room.0, roomMark: room.1, serverNotices: try ServerNoticeRoom.of(nid, in: snapshot)))
        }
        return MentionRowsPage(rows: rows, more: page.more, history: try NotificationHistory.encryptedHistory(parameters.mentions.rooms, in: snapshot))
    }

    /// Reads the same directness and join-rule glyph as the Home list.
    private static func conversation(_ room: RoomId, facts: RoomFacts, in snapshot: borrowing ReadTransaction) throws(StoreFailure)
        -> (RoomDisplayName?, MentionConversationMark)
    {
        let access = RoomAccessGlyph(joinRule: try facts.joinRule(of: room, in: snapshot))
        switch try RoomSummaryRead.summary(of: room, in: snapshot) {
        case .summarised(let summary):
            return (summary.displayName, summary.directness == .direct ? .person : .room(access))
        case .notSummarised:
            return (nil, .room(access))
        }
    }

    /// The rows, each message classified as its conversation shows it, and the diff from what the list shows.
    package func build(_ page: MentionRowsPage, parameters: MentionRowsParameters, prior: Prior<MentionRowsOutput>) -> MentionRowsOutput {
        let account = parameters.mentions.account
        let items = page.rows.compactMap { row -> MentionRow? in
            let classifier = EventClassifier(account: own.user, thread: .main, serverNotices: row.serverNotices, formatter: parameters.formatter)
            let event = classifier.referenced(row.source)
            guard case .shown = event else {
                return nil
            }
            let record = row.record
            return MentionRow(
                id: record.event, room: record.room, roomName: row.roomName, time: parameters.formatter.time(of: record.time), event: event,
                destination: .event(account, record.room, record.event, record.thread), roomMark: row.roomMark)
        }
        let diff: ListDiff =
            switch prior {
            case .nothingShown: .inserting(count: items.count)
            case .shown(let shown): ListDiffer.diff(from: shown.items, to: items)
            }
        return MentionRowsOutput(items: items, diff: diff, more: page.more, history: page.history)
    }
}

/// What the Mentions view shows: the records' parameters and the formatter of times.
nonisolated package struct MentionRowsParameters: Sendable, Equatable {
    /// The account, the conversations and the page.
    package let mentions: MentionsParameters
    /// The formatter of times.
    package let formatter: TimeFormatter
}

/// One snapshot's rows.
nonisolated package struct MentionRowsPage: Sendable {
    /// The rows, newest first.
    package let rows: [MentionRowRead]
    /// Whether more records follow.
    package let more: PageMore
    /// Whether the conversations hold encrypted history this Mac cannot read yet.
    package let history: EncryptedHistory
}

/// One record with what the snapshot holds of its message and conversation.
nonisolated package struct MentionRowRead: Sendable {
    /// The record.
    package let record: HistoryRecord
    /// Its message.
    package let source: ReferencedSource
    /// Its conversation's name, once summarised.
    package let roomName: RoomDisplayName?
    /// The conversation's mark using the room list's access rule.
    package let roomMark: MentionConversationMark
    /// Whether the conversation is the server-notices room.
    package let serverNotices: ServerNoticeRoom
}

/// The conversation mark above a mention, drawn in the same meaning as its Home row.
nonisolated package enum MentionConversationMark: Sendable, Equatable {
    /// A direct conversation.
    case person
    /// A room or space and its access glyph.
    case room(RoomAccessGlyph)
}

/// One row of the Mentions view.
nonisolated package struct MentionRow: Sendable, Identifiable, Equatable {
    /// The message.
    package let id: EventId
    /// Its conversation.
    package let room: RoomId
    /// The conversation's name, once summarised.
    package let roomName: RoomDisplayName?
    /// The message's time, formatted.
    package let time: String
    /// The message as a quote shows it: its sender and text.
    package let event: ReferencedEvent
    /// Where choosing the row goes: the message, in its timeline.
    package let destination: Destination
    /// The visual kind of the conversation when its room facts are available.
    package let roomMark: MentionConversationMark?

    /// A row from its parts.
    package init(
        id: EventId, room: RoomId, roomName: RoomDisplayName?, time: String, event: ReferencedEvent, destination: Destination,
        roomMark: MentionConversationMark? = nil
    ) {
        self.id = id
        self.room = room
        self.roomName = roomName
        self.time = time
        self.event = event
        self.destination = destination
        self.roomMark = roomMark
    }
}

/// What the builder produces.
nonisolated package struct MentionRowsOutput: Sendable {
    /// The rows, newest first.
    package let items: [MentionRow]
    /// The change from the rows shown before.
    package let diff: ListDiff
    /// Whether more rows exist beyond the page.
    package let more: PageMore
    /// Whether the conversations hold encrypted history this Mac cannot read yet, whose mentions the rows may lack: the
    /// server never lists a mention inside an encrypted message, so the list's end says so (DESIGN.md 3.5.6).
    package let history: EncryptedHistory
}

/// What the Mentions view shows.
package enum MentionRowsContent {
    /// The first read has not finished.
    case loading
    /// The rows.
    case loaded(MentionRowsOutput)
    /// The last read failed; the rows before stay shown.
    case failedKeeping(MentionRowsOutput, StoreFailure)
    /// The first read failed.
    case failed(StoreFailure)
}
