package import FabricCore
package import FabricE2EE
package import FabricStore
package import FabricSync
package import Foundation

/// The room list's live query (ES 1.8.4; DC 10.6): one snapshot reads the page of list rows in `RoomListOrder`
/// order, filtered, with each row's summary; the builder makes the cells' items and the diff by room ID.
///
/// It listens to the projections the rows are made of (summaries, counts, list order, the space graph, outgoing
/// items, room health), never to timelines, so a busy room costs the list one read per frame at most; and to trust,
/// since a latest message from a device its owner has not cross-signed is not previewed (owner decision 16, answer 5;
/// CR-W7-22), which the read decides through EI's `TrustReader` and this device. A sending device listed or
/// cross-signed later changes only trust, so the list reads again; a latest message decrypted later changes its
/// summary (DC's `RoomSummary` follows decryption), whose read decides the authenticity in the same snapshot, so the
/// list does not listen to every decryption of the account's busy rooms.
nonisolated package struct RoomListDefinition: LiveQueryDefinition {
    /// This device of the account, for the authenticity of its own user's messages.
    package let own: OwnDevice

    /// The definition for `own`'s account.
    package init(own: OwnDevice) {
        self.own = own
    }

    /// The projections a list row is made of, and the trust its preview's authenticity is read from.
    package var interest: Set<InputKind> {
        [.summary, .unreadCounts, .roomListOrder, .spaceGraph, .outgoing, .health, .trust]
    }

    /// Any change of those projections concerns the list, whichever room it is in.
    package func touches(_ changes: DirtySet, parameters: RoomListParameters) -> Bool {
        ChangeMatch.touches(changes, kinds: interest)
    }

    /// The filtered page and each row's summary, in one snapshot.
    package func read(_ parameters: RoomListParameters, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> RoomListPage {
        let limit = try parameters.rows.limit()
        let probe = limit.probe
        let rows: [RoomListRow]
        switch parameters.filter {
        case .all: rows = try snapshot.query(RoomListPageQuery.all, probe)
        case .unread: rows = try snapshot.query(RoomListPageQuery.unread, probe)
        case .people: rows = try snapshot.query(RoomListPageQuery.direct, probe)
        case .section(let section): rows = try snapshot.query(KeyedRoomListQuery.section, FabricStore.Parameters(section.rawValue, probe))
        case .space(let space):
            guard case .interned(let nid) = try snapshot.lookup(space) else {
                return RoomListPage(entries: [], continuation: .end)
            }
            rows = try snapshot.query(KeyedRoomListQuery.space, FabricStore.Parameters(nid.value, probe))
        }
        let page = ValuePage(fetched: rows, limit: limit, cursor: \.cursor)
        var entries: [RoomListEntry] = []
        entries.reserveCapacity(page.items.count)
        let latest = LatestMessageReader(own: own)
        for row in page.items {
            let summary = try RoomSummaryRead.summary(of: row.room, in: snapshot)
            let source: LatestMessageSource
            switch summary {
            case .summarised(let record): source = try latest.source(of: record, in: row.room, snapshot: snapshot)
            case .notSummarised: source = .ordinary
            }
            entries.append(RoomListEntry(row: row, summary: summary, latest: source))
        }
        return RoomListPage(entries: entries, continuation: page.continuation)
    }

    /// The items of `page` and the diff from what the list shows.
    package func build(_ page: RoomListPage, parameters: RoomListParameters, prior: Prior<RoomListOutput>) -> RoomListOutput {
        let items = page.entries.compactMap { Self.item($0, locale: parameters.locale) }
        let diff: ListDiff =
            switch prior {
            case .nothingShown: .inserting(count: items.count)
            case .shown(let shown): ListDiffer.diff(from: shown.items, to: items)
            }
        let more: PageMore =
            switch page.continuation {
            case .more: .available
            case .end: .complete
            }
        return RoomListOutput(items: items, diff: diff, more: more)
    }

    /// The item of one entry; a row whose stored name does not decode is left out of this build (it is `corruptRow`
    /// for DC's repair), never shown with an invented name.
    private static func item(_ entry: RoomListEntry, locale: Locale) -> RoomListItem? {
        let row = entry.row
        switch entry.summary {
        case .summarised(let summary):
            return RoomListItem(
                id: row.room, section: row.section, title: RoomTitle(summary.displayName, locale: locale),
                avatar: summary.avatar.map(RoomAvatar.media) ?? .none, preview: preview(of: summary, latest: entry.latest), badge: RoomBadge(row.unread),
                directness: summary.directness, encryption: summary.encryption, sendQueue: row.sendQueue, health: row.health)
        case .notSummarised:
            guard let name = try? row.displayName.decoded() else {
                return nil
            }
            return RoomListItem(
                id: row.room, section: row.section, title: RoomTitle(name, locale: locale), avatar: .none, preview: .none,
                badge: RoomBadge(row.unread), directness: .notDirect, encryption: .unknown, sendQueue: row.sendQueue, health: row.health)
        }
    }

    /// The second line of a summarised room: never the text or media of a message from a device its owner has not
    /// cross-signed.
    private static func preview(of summary: RoomSummaryRecord, latest: LatestMessageSource) -> RoomPreview {
        if case .unverifiedDevice(let sender) = latest {
            return .fromUnverifiedDevice(sender)
        }
        return switch (summary.preview, summary.latest) {
        case (.text(let text), _): .text(text)
        case (.undecryptable, _): .undecryptable
        case (.redacted, _): .redacted
        case (.media, _): .media
        case (.none, .outgoing(let transaction)): .outgoing(transaction)
        case (.none, .event), (.none, .none): .none
        }
    }
}

/// What the room list shows: a filter and how many rows.
nonisolated package struct RoomListParameters: Sendable, Equatable {
    /// The filter.
    package let filter: RoomListFilter
    /// How many rows to read: the first page of 60 at launch (DC 2.7), growing as the user scrolls.
    package let rows: PageRows
    /// The locale titles are formatted in.
    package let locale: Locale

    /// Parameters from their parts.
    package init(filter: RoomListFilter, rows: PageRows, locale: Locale) {
        self.filter = filter
        self.rows = rows
        self.locale = locale
    }
}

/// The room list's filters (DC 10.6).
nonisolated package enum RoomListFilter: Sendable, Hashable {
    /// Every room.
    case all
    /// Rooms with something unread or marked unread.
    case unread
    /// Direct chats.
    case people
    /// One section (favourites, low priority, invites, server notices).
    case section(ListSection)
    /// The rooms of a space and its subspaces.
    case space(RoomId)
}

/// One snapshot's rows.
nonisolated package struct RoomListPage: Sendable {
    /// The rows with their summaries, in list order.
    package let entries: [RoomListEntry]
    /// Whether more rows follow the page.
    package let continuation: PageContinuation<RoomListCursor>
}

/// One row as read: DC's list row and the room's summary.
nonisolated package struct RoomListEntry: Sendable {
    /// The list row.
    package let row: RoomListRow
    /// The summary.
    package let summary: RoomSummaryLookup
    /// Where the summary's latest message came from, for its preview.
    package let latest: LatestMessageSource
}

/// What the room list's builder produces.
nonisolated package struct RoomListOutput: Sendable {
    /// The items, in list order.
    package let items: [RoomListItem]
    /// The change from the items shown before.
    package let diff: ListDiff
    /// Whether more rows exist beyond the limit.
    package let more: PageMore
}

/// Whether a paged list (rooms, members) holds every row of its query.
nonisolated package enum PageMore: Sendable, Equatable {
    /// More rows follow; the view asks for them when it scrolls near the end.
    case available
    /// Every row is loaded.
    case complete
}
