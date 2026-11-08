package import FabricCore
package import FabricE2EE
internal import FabricJSON
internal import FabricNotify
internal import FabricProtocol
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

    /// The projections a list row is made of, the trust its preview's authenticity is read from, the push rules its
    /// Hide Alerts mark is read from and the room state its join-rule glyph and the space scope's name and topic are.
    package var interest: Set<InputKind> {
        [.summary, .unreadCounts, .roomListOrder, .spaceGraph, .outgoing, .health, .trust, .pushRules, .roomState]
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
                return RoomListPage(entries: [], continuation: .end, scope: .space(space, name: nil, topic: nil))
            }
            rows = try snapshot.query(KeyedRoomListQuery.space, FabricStore.Parameters(nid.value, probe))
        }
        let page = ValuePage(fetched: rows, limit: limit, cursor: \.cursor)
        let tags: [UserTag] =
            switch parameters.filter {
            case .all: try UserTagReads.tags(in: snapshot)
            case .unread, .people, .section, .space: []
            }
        let listed = try Self.rows(of: page, filter: parameters.filter, tags: tags, limit: limit, in: snapshot)
        var entries: [RoomListEntry] = []
        entries.reserveCapacity(listed.count)
        let latest = LatestMessageReader(own: own)
        let facts = RoomFacts(account: own.user)
        let hidden = try NotificationRulesReading.roomsWithAlertsHidden(listed.map(\.room), account: own.user, in: snapshot)
        for row in listed {
            let summary = try RoomSummaryRead.summary(of: row.room, in: snapshot)
            let source: LatestMessageSource
            switch summary {
            case .summarised(let record): source = try latest.source(of: record, in: row.room, snapshot: snapshot)
            case .notSummarised: source = .ordinary
            }
            let access = RoomAccessGlyph(joinRule: try Self.joinRule(of: row.room, facts: facts, in: snapshot))
            entries.append(
                RoomListEntry(row: row, summary: summary, latest: source, access: access, alerts: hidden.contains(row.room) ? .hidden : .shown))
        }
        return RoomListPage(entries: entries, continuation: page.continuation, scope: try Self.scope(of: parameters.filter, facts: facts, in: snapshot))
    }

    /// The page's rows, and while more rows follow it the rows the sidebar places above them that the page has not
    /// reached (DESIGN.md 3.4.3, 3.5.5): in the whole account, the first `limit` rooms under each user tag (their
    /// sections lead the list, and so every tag is known to the Filter menu) and the server notices room (it leads
    /// Direct Messages while unread, and DC lists it last); in the DMs view, the server notices room. They follow the
    /// page's rows, each room once.
    private static func rows(
        of page: ValuePage<RoomListRow, RoomListCursor>, filter: RoomListFilter, tags: [UserTag], limit: PageLimit, in snapshot: borrowing ReadTransaction
    ) throws(StoreFailure) -> [RoomListRow] {
        guard case .more = page.continuation else {
            return page.items
        }
        var extra: [RoomListRow] = []
        switch filter {
        case .all:
            for tag in tags {
                extra += try UserTagReads.rooms(tagged: tag.name, probe: Int64(limit.value), in: snapshot)
            }
            extra += try snapshot.query(KeyedRoomListQuery.section, FabricStore.Parameters(ListSection.serverNotices.rawValue, limit.probe))
        case .people:
            extra += try snapshot.query(KeyedRoomListQuery.section, FabricStore.Parameters(ListSection.serverNotices.rawValue, limit.probe))
        case .unread, .section, .space:
            break
        }
        var known = Set(page.items.map(\.room))
        return page.items + extra.filter { known.insert($0.room).inserted }
    }

    /// The wire value of `room`'s `m.room.join_rules`, nil when it has none that reads.
    private static func joinRule(of room: RoomId, facts: RoomFacts, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> String? {
        guard case .content(let content) = try facts.state("m.room.join_rules", of: room, in: snapshot) else {
            return nil
        }
        return try? content["join_rule"]?.string()
    }

    /// What the list header names for `filter` (DESIGN.md 3.4.2): the whole account, or a space with its name and
    /// the first line of its topic.
    private static func scope(of filter: RoomListFilter, facts: RoomFacts, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> ListScope {
        if case .people = filter {
            return .directMessages
        }
        guard case .space(let space) = filter else {
            return .account
        }
        var name: RoomDisplayName?
        if case .summarised(let summary) = try RoomSummaryRead.summary(of: space, in: snapshot) {
            name = summary.displayName
        }
        var topic: String?
        if case .content(let content) = try facts.state("m.room.topic", of: space, in: snapshot), let text = try? content["topic"]?.string() {
            topic = text.split(whereSeparator: \.isNewline).first.map(String.init)
        }
        return .space(space, name: name, topic: topic?.isEmpty == false ? topic : nil)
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
        let scope: ListScopeTitle =
            switch page.scope {
            case .account: .account
            case .directMessages: .directMessages
            case .space(let space, let name, let topic): .space(space, name: name.map { RoomTitle($0, locale: parameters.locale) }, topic: topic)
            }
        return RoomListOutput(items: items, diff: diff, more: more, scope: scope)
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
                directness: summary.directness, encryption: summary.encryption, sendQueue: row.sendQueue, health: row.health, kind: summary.kind,
                access: entry.access, alerts: entry.alerts, userTags: userTags(of: summary.tags), activity: summary.activity.timestamp, standing: row.standing)
        case .notSummarised:
            guard let name = try? row.displayName.decoded() else {
                return nil
            }
            return RoomListItem(
                id: row.room, section: row.section, title: RoomTitle(name, locale: locale), avatar: .none, preview: .none,
                badge: RoomBadge(row.unread), directness: .notDirect, encryption: .unknown, sendQueue: row.sendQueue, health: row.health,
                access: entry.access, alerts: entry.alerts, standing: row.standing)
        }
    }

    /// The user tags of a room's `m.tag` (`tags.md`): `u.*` and bare tags, never `m.*` or another client's
    /// `tld.name.*`, each with its order.
    private static func userTags(of tags: RoomTags) -> [RowUserTag] {
        tags.entries.compactMap { entry in
            guard case .user(let tag) = entry.name.meaning else {
                return nil
            }
            return RowUserTag(name: tag.name, displayName: tag.displayName, order: entry.order.flatMap(Double.init))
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
    /// Direct chats and the server notices room: the DMs view (DESIGN.md 3.5.5).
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
    /// The scope the filter names.
    package let scope: ListScope
}

/// The scope a page was read in, as read: the whole account or a space with its stored name and topic.
nonisolated package enum ListScope: Sendable {
    /// The whole account.
    case account
    /// The DMs view: the account's direct conversations.
    case directMessages
    /// A space, its name when summarised and the first line of its topic.
    case space(RoomId, name: RoomDisplayName?, topic: String?)
}

/// The scope the list header names (DESIGN.md 3.4.2).
nonisolated package enum ListScopeTitle: Sendable, Equatable {
    /// The whole account: "Home".
    case account
    /// The DMs view: "Direct Messages" (DESIGN.md 3.5.5).
    case directMessages
    /// A space: its title when known, and the first line of its topic.
    case space(RoomId, name: RoomTitle?, topic: String?)
}

/// One row as read: DC's list row and the room's summary.
nonisolated package struct RoomListEntry: Sendable {
    /// The list row.
    package let row: RoomListRow
    /// The summary.
    package let summary: RoomSummaryLookup
    /// Where the summary's latest message came from, for its preview.
    package let latest: LatestMessageSource
    /// Who may join the room.
    package let access: RoomAccessGlyph
    /// Whether its alerts are hidden.
    package let alerts: RowAlerts
}

/// What the room list's builder produces.
nonisolated package struct RoomListOutput: Sendable {
    /// The items, in list order.
    package let items: [RoomListItem]
    /// The change from the items shown before.
    package let diff: ListDiff
    /// Whether more rows exist beyond the limit.
    package let more: PageMore
    /// The scope the list header names.
    package let scope: ListScopeTitle
}

/// Whether a paged list (rooms, members) holds every row of its query.
nonisolated package enum PageMore: Sendable, Equatable {
    /// More rows follow; the view asks for them when it scrolls near the end.
    case available
    /// Every row is loaded.
    case complete
}
