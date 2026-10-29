package import FabricCore
package import FabricNotify
package import FabricStore
internal import FabricSync

/// The Mentions list's live query (owner decision 16, answer 17; DESIGN [S5]; CR-W7-19): one account's highlight
/// records from PN's stored history of notification decisions, newest first, narrowed to a set of conversations, each
/// row able to open its message at the event (`Destination.event`).
///
/// Only highlight records are listed (a mention of the user, `@room` from a sender allowed to notify the room, a
/// keyword or a highlight rule), never records that only notify. A message redacted since leaves the list. It listens
/// to the ledger's output, which every new record marks, and to redactions.
///
/// ```swift
/// let query = LiveQuery(MentionsDefinition(), parameters: MentionsParameters(account: key, rooms: .every, rows: .roomListFirstPage))
/// ```
nonisolated package struct MentionsDefinition: LiveQueryDefinition {
    /// The definition.
    package init() {}

    /// The ledger's records and the redactions that remove a message from the list.
    package var interest: Set<InputKind> {
        [.notificationLedger, .redactions]
    }

    /// Any record or redaction may change the list, whichever room it is in.
    package func touches(_ changes: DirtySet, parameters: MentionsParameters) -> Bool {
        ChangeMatch.touches(changes, kinds: interest)
    }

    /// The newest records, one more than the page to learn whether more follow.
    package func read(_ parameters: MentionsParameters, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> MentionsPage {
        let limit = try parameters.rows.limit()
        let probe: PageLimit
        do throws(PageLimitError) {
            probe = try PageLimit(min(limit.value + 1, PageLimit.maximum))
        } catch {
            throw .constraint(ConstraintName(kind: .storeInvariant, detail: "mentions page of \(limit.value) rows outside DC's bounds"))
        }
        let records = try NotificationHistory.highlights(parameters.rooms, page: HistoryPage(limit: probe, after: nil), in: snapshot)
        let more: PageMore = records.count > limit.value ? .available : .complete
        return MentionsPage(records: Array(records.prefix(limit.value)), more: more)
    }

    /// The rows of `page` and the diff from what the list shows.
    package func build(_ page: MentionsPage, parameters: MentionsParameters, prior: Prior<MentionsOutput>) -> MentionsOutput {
        let items = page.records.map { record in
            MentionItem(
                id: record.event, room: record.room, time: record.time,
                destination: .event(parameters.account, record.room, record.event, record.thread))
        }
        let diff: ListDiff =
            switch prior {
            case .nothingShown: .inserting(count: items.count)
            case .shown(let shown): ListDiffer.diff(from: shown.items, to: items)
            }
        return MentionsOutput(items: items, diff: diff, more: page.more)
    }
}

/// What the Mentions list shows: one account's records of a set of conversations.
nonisolated package struct MentionsParameters: Sendable, Equatable {
    /// The account.
    package let account: AccountKey
    /// The conversations: every one, or the current scope's (a space's).
    package let rooms: HistoryRooms
    /// How many rows to read, growing as the user scrolls.
    package let rows: PageRows

    /// Parameters from their parts.
    package init(account: AccountKey, rooms: HistoryRooms, rows: PageRows) {
        self.account = account
        self.rooms = rooms
        self.rows = rows
    }
}

/// One snapshot's records.
nonisolated package struct MentionsPage: Sendable {
    /// The records, newest first.
    package let records: [HistoryRecord]
    /// Whether more records follow.
    package let more: PageMore
}

/// One row of the Mentions list.
nonisolated package struct MentionItem: Sendable, Identifiable, Equatable {
    /// The message (unique within an account's list).
    package let id: EventId
    /// Its conversation.
    package let room: RoomId
    /// The message's `origin_server_ts`, for the row's time.
    package let time: ServerInstant
    /// Where choosing the row goes: the message, in its timeline (the thread of a thread reply).
    package let destination: Destination
}

/// The list as built.
nonisolated package struct MentionsOutput: Sendable {
    /// The rows, newest first.
    package let items: [MentionItem]
    /// The change from the rows shown before.
    package let diff: ListDiff
    /// Whether more rows exist beyond the page.
    package let more: PageMore
}
