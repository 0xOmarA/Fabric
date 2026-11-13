package import FabricCore
package import FabricE2EE
package import FabricNotify
package import FabricStore
package import FabricSync
internal import Observation

/// The Mentions view's rows (DESIGN.md 3.5.6): `MentionsDefinition`'s highlight records, newest first, each with what
/// its row shows read in the same snapshot: the message as a quote reads it (sender, text, decryption), and its
/// conversation's name. A message the store no longer shows (redacted since, an ignored or blocked sender) leaves the
/// list, as the records' own read already drops redacted ones.
///
/// ```swift
/// let mentions = MentionsListModel(own: device, scope: .every, reader: pool, feed: feed, scheduler: scheduler, formatter: formatter)
/// ```
package final class MentionsListModel: Observable {
    /// The live query.
    private let query: LiveQuery<MentionRowsDefinition>
    /// Observation bookkeeping.
    private let registrar = ObservationRegistrar()
    /// The rows shown.
    private var storedRows: MentionRowsContent = .loading

    /// The mentions of `own`'s account in `rooms`.
    package init(own: OwnDevice, rooms: HistoryRooms, reader: any SnapshotReading, feed: ChangeFeed, scheduler: any FrameScheduling, formatter: TimeFormatter) {
        query = LiveQuery(
            definition: MentionRowsDefinition(own: own),
            parameters: MentionRowsParameters(
                mentions: MentionsParameters(account: own.account, rooms: rooms, rows: .roomListFirstPage), formatter: formatter),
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

    /// The tasks the model owns (tests check none outlives it).
    package var runningTasks: Int {
        query.runningTasks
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
    }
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

    /// The records' inputs, and what a row shows of its message and conversation: decryption, edits, names.
    package var interest: Set<InputKind> {
        records.interest.union([.decryption, .relations, .summary, .timeline, .trust])
    }

    /// Any change of those inputs, wherever it is marked: the rows span every conversation of the scope.
    package func touches(_ changes: DirtySet, parameters: MentionRowsParameters) -> Bool {
        ChangeMatch.touches(changes, kinds: interest)
    }

    /// The records and, for each, its message and its conversation's name.
    package func read(_ parameters: MentionRowsParameters, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> MentionRowsPage {
        let page = try records.read(parameters.mentions, in: snapshot)
        var rows: [MentionRowRead] = []
        var names: [RoomId: SenderNames] = [:]
        for record in page.records {
            guard case .interned(let nid) = try snapshot.lookup(record.room) else {
                continue
            }
            let read = try SourceEventReader(room: record.room, own: own, names: names[record.room] ?? SenderNames()).referenced(record.event, in: snapshot)
            names[record.room] = read.names
            let roomName: RoomDisplayName? =
                switch try RoomSummaryRead.summary(of: record.room, in: snapshot) {
                case .summarised(let summary): summary.displayName
                case .notSummarised: nil
                }
            rows.append(MentionRowRead(record: record, source: read.source, roomName: roomName, serverNotices: try ServerNoticeRoom.of(nid, in: snapshot)))
        }
        return MentionRowsPage(rows: rows, more: page.more)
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
                destination: .event(account, record.room, record.event, record.thread))
        }
        let diff: ListDiff =
            switch prior {
            case .nothingShown: .inserting(count: items.count)
            case .shown(let shown): ListDiffer.diff(from: shown.items, to: items)
            }
        return MentionRowsOutput(items: items, diff: diff, more: page.more)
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
}

/// One record with what the snapshot holds of its message and conversation.
nonisolated package struct MentionRowRead: Sendable {
    /// The record.
    package let record: HistoryRecord
    /// Its message.
    package let source: ReferencedSource
    /// Its conversation's name, once summarised.
    package let roomName: RoomDisplayName?
    /// Whether the conversation is the server-notices room.
    package let serverNotices: ServerNoticeRoom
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
}

/// What the builder produces.
nonisolated package struct MentionRowsOutput: Sendable {
    /// The rows, newest first.
    package let items: [MentionRow]
    /// The change from the rows shown before.
    package let diff: ListDiff
    /// Whether more rows exist beyond the page.
    package let more: PageMore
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
