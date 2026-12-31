package import FabricCore
package import FabricE2EE
internal import FabricJSON
internal import FabricNotify
package import FabricProtocol
internal import FabricRichText
package import FabricStore
package import FabricSync
package import Foundation
internal import Synchronization

/// The room list's live query (ES 1.8.4; DC 10.6): one snapshot reads the page of list rows in `RoomListOrder`
/// order, filtered, with each row's summary; the builder makes the cells' items.
///
/// The sidebar reads summaries and trust in one snapshot. Only the DMs list also looks at the
/// two positions before a preview, so it follows edits, decryption and gaps in that run too.
nonisolated package struct RoomListDefinition: LiveQueryDefinition {
    /// This device of the account, for the authenticity of its own user's messages.
    package let own: OwnDevice
    private let pushRules = StoredPushRules()

    /// The definition for `own`'s account.
    package init(own: OwnDevice) {
        self.own = own
    }

    /// The joined rooms with unread work, independent of the sidebar filter and loaded page.
    package static func unreadJoinedRooms(in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> [RoomId] {
        try snapshot.query(RoomListPageQuery.unread, Int64.max).compactMap { row in
            guard row.standing == .member, row.section != .invites else {
                return nil
            }
            return row.room
        }
    }

    /// The projections a list row is made of, the trust its preview's authenticity is read from, the push rules its
    /// Hide Alerts mark is read from and the room state its join-rule glyph and the space scope's name and topic are.
    private var rowChanges: Set<InputKind> {
        [.summary, .unreadCounts, .roomListOrder, .spaceGraph, .outgoing, .health, .trust, .pushRules, .roomState]
    }

    package var interest: Set<InputKind> {
        rowChanges.union([.timeline, .decryption, .relations, .redactions, .accountData, .membership])
    }

    /// Only the DMs page reads more than the latest preview. A change to a
    /// previous message must also retire a prepared copy of that page.
    package func touches(_ changes: DirtySet, parameters: RoomListParameters) -> Bool {
        ChangeMatch.touches(changes, kinds: parameters.filter == .people ? interest : rowChanges)
    }

    /// The filtered page and each row's summary, in one snapshot.
    package func read(_ parameters: RoomListParameters, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> RoomListPage {
        let limit = parameters.rowCount
        let probe = Int64(limit) + 1
        let rows: [RoomListRow]
        var dates: [RoomId: DirectMessageDate] = [:]
        var unreadDirect: [RoomListRow] = []
        let tags = try UserTagReads.tags(in: snapshot)
        switch parameters.filter {
        case .all:
            // Keep the first page, including reachable DMs and their unread
            // badges. Grow the room section before filling in the later DMs.
            let initial = PageRows.roomListFirstPage.value
            if limit <= initial {
                rows = try snapshot.query(RoomListPageQuery.all, probe)
            } else {
                let first = try snapshot.query(RoomListPageQuery.all, Int64(initial))
                if first.count == initial, let last = first.last {
                    let count = probe - Int64(initial)
                    let keys = count + Int64(PageLimit.maximum)
                    rows = try first + snapshot.query(ConversationsSQL.homeContinuation, FabricStore.Parameters(last.sidebarOrder, keys, count))
                } else {
                    rows = first
                }
            }
        case .unread: rows = try snapshot.query(RoomListPageQuery.unread, probe)
        case .people:
            let dated = try directMessages(limit: probe, unreadOnly: false, in: snapshot)
            rows = dated.map(\.row)
            for entry in dated {
                dates[entry.row.room] = entry.date
            }
            if dated.count > limit, parameters.unreadRows {
                let unread = try directMessages(limit: Int64(limit), unreadOnly: true, in: snapshot)
                for entry in unread {
                    dates[entry.row.room] = entry.date
                }
                unreadDirect = unread.map(\.row)
            }
        case .section(let section): rows = try snapshot.query(KeyedRoomListQuery.section, FabricStore.Parameters(section.rawValue, probe))
        case .space(let space):
            try Self.reachScopedRead()
            guard case .interned(let nid) = try snapshot.lookup(space) else {
                return RoomListPage(entries: [], more: .complete, scope: .space(space, name: nil, topic: nil, sections: SpaceSectionsRead(children: [], subspaces: [])), accountTags: tags)
            }
            rows = try snapshot.query(KeyedRoomListQuery.space, FabricStore.Parameters(nid.value, probe))
        }
        return try read(rows: rows, extra: unreadDirect, dates: dates, parameters: parameters, tags: tags, snapshot: snapshot)
    }

    /// Filters candidates before counting them toward the page, including its continuation probe.
    private func directMessages(limit: Int64, unreadOnly: Bool, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> [DatedDirectMessageRow] {
        let facts = RoomFacts(account: own.user)
        var dated: [DatedDirectMessageRow] = []
        var offset: Int64 = 0
        while dated.count < limit {
            let candidates = try snapshot.query(
                ConversationsSQL.directMessagePage, FabricStore.Parameters(limit, own.user.rawValue, unreadOnly ? Int64(1) : Int64(0), offset))
            for entry in candidates {
                let room = entry.row.room
                if entry.directness == .direct || entry.row.section == .serverNotices {
                    dated.append(entry)
                } else if case .summarised(let summary) = try RoomSummaryRead.summary(of: room, in: snapshot),
                    try inferredDirectPeer(of: entry.row, summary: summary, rule: facts.joinRule(of: room, in: snapshot), in: snapshot) != nil
                {
                    dated.append(entry)
                }
                if dated.count == limit { return dated }
            }
            if candidates.count < limit { break }
            offset += Int64(candidates.count)
        }
        return dated
    }

    private func inferredDirectPeer(
        of row: RoomListRow, summary: RoomSummaryRecord, rule: JoinRuleReading, in snapshot: borrowing ReadTransaction
    ) throws(StoreFailure) -> UserId? {
        guard summary.directness != .direct, row.section != .invites, row.standing == .member else { return nil }
        return try ConversationFaces.unmarkedDirectPeer(of: row.room, own: own.user, summary: summary, joinRule: rule, in: snapshot)
    }

    /// The crash point a space's list read reaches, indexed by the reads of the process (C-143): a debug copy launched
    /// with `FABRIC_CRASH_POINTS=roomList.scopedRead(0)=fail` fails its first space read as the store would, so a look
    /// sees the space's notice and Try Again; release builds never arm it.
    package static let scopedReadPoint = "roomList.scopedRead"

    /// How many space reads the process has reached, the index of the next.
    private static let scopedReads = Atomic<Int>(0)

    /// Reaches `roomList.scopedRead(k)` for the process's `k`-th space read; an armed `fail` rule throws a
    /// `storeInvariant` constraint naming the point, as a failed store read would.
    package static func reachScopedRead() throws(StoreFailure) {
        let point = CrashPoint(scopedReadPoint, index: scopedReads.add(1, ordering: .relaxed).oldValue)
        guard case .fail = point.reach() else {
            return
        }
        throw .constraint(ConstraintName(kind: .storeInvariant, detail: "injected failure at \(point.text)"))
    }

    /// Reads the summaries and row details for the page in the same snapshot as its dates.
    private func read(
        rows: [RoomListRow], extra: [RoomListRow], dates: [RoomId: DirectMessageDate],
        parameters: RoomListParameters, tags: [UserTag], snapshot: borrowing ReadTransaction
    ) throws(StoreFailure) -> RoomListPage {
        let sidebar = try Self.sidebarRows(of: rows, parameters: parameters, tags: tags, in: snapshot)
        var listed = sidebar.rows
        if !extra.isEmpty {
            let known = Set(listed.map(\.room))
            listed += extra.filter { !known.contains($0.room) }
        }
        var entries: [RoomListEntry] = []
        entries.reserveCapacity(listed.count)
        let latest = LatestMessageReader(own: own, expected: try ClearArrival.expectedRooms(in: snapshot))
        let facts = RoomFacts(account: own.user)
        let hidden = try NotificationRulesReading.roomsWithAlertsHidden(listed.map(\.room), account: own.user, in: snapshot, decoder: pushRules)
        for row in listed {
            let summary = try RoomSummaryRead.summary(of: row.room, in: snapshot)
            let rule = row.section == .invites ? try facts.strippedJoinRule(of: row.room, in: snapshot) : try facts.joinRule(of: row.room, in: snapshot)
            let access = RoomAccessGlyph(joinRule: rule)
            let inviter = row.section == .invites ? try facts.invitingPerson(of: row.room, in: snapshot).map(InviterName.init) : nil
            var knocked = false
            if row.section == .invites, case .known(.knocked) = try facts.ownMembership(of: row.room, in: snapshot) {
                knocked = true
            }
            var people = DirectPeople.none
            var peerAside: ServerName?
            var face = ConversationFace.room
            var inferredDirect = false
            var preview = RoomPreview.none
            if case .summarised(let record) = summary {
                // Who the row is drawn as, by the one rule the header and the intro follow (`ConversationFaces`).
                if let peer = try inferredDirectPeer(of: row, summary: record, rule: rule, in: snapshot) {
                    face = .person(peer)
                    inferredDirect = true
                } else {
                    face = try ConversationFaces.face(of: row.room, own: own.user, summary: record, in: snapshot)
                }
                people = try Self.people(of: face, in: row.room, own: own.user, facts: facts, snapshot: snapshot)
                preview = try latest.preview(
                    of: record, in: row.room, group: people.lead != nil,
                    namesFiles: dates[row.room] != nil && row.standing == .member, snapshot: snapshot)
                if dates[row.room] != nil, row.standing == .member, record.directness == .direct,
                   case .person(let peer) = face, peer != own.user, case .text(let last) = preview,
                   case .event(let newest) = record.latest {
                    let context = try startOfExchange(row.room, with: peer, endingAt: newest, locale: parameters.locale, in: snapshot)
                    if !context.isEmpty { preview = .exchange(earlier: context, latest: last) }
                }
                // A person from another server named like someone the account shares a conversation with: their server,
                // dimmed after the name (`PersonAsides.lookAlike`).
                if let peer = people.peer, peer != own.user {
                    peerAside = try PersonAsides.lookAlike(of: peer, in: row.room, own: own.user, snapshot: snapshot)?.server
                }
            }
            var ownName: UserText?
            if face == .person(own.user) {
                ownName = try OwnConversation.name(of: own.user, in: row.room, snapshot: snapshot)
            }
            var outgoingWait: OutgoingListWait?
            if case .summarised(let record) = summary, case .outgoing(let transaction) = record.latest {
                outgoingWait = try OutgoingParking.wait(of: transaction, in: row.room, snapshot: snapshot)
            }
            let addresses = try face == .room && row.standing == .member && row.section != .invites
                ? facts.publishedAddresses(of: row.room, in: snapshot) : []
            entries.append(
                RoomListEntry(
                    row: row, summary: summary, latest: preview, access: access, alerts: hidden.contains(row.room) ? .hidden : .shown,
                    inviter: inviter, standing: knocked ? .knocked : row.standing, directPeer: people.peer, groupLead: people.lead,
                    personAvatar: people.avatar, directOthers: people.others, peerAside: peerAside, addresses: addresses, face: face,
                    directMessageDate: dates[row.room],
                    outgoingWait: outgoingWait, stack: people.stack, ownName: ownName, inferredDirect: inferredDirect,
                    unreadBeyondPage: sidebar.unreadOnly.contains(row.room),
                    pagedTags: sidebar.tags.map { $0[row.room] ?? [:] }, tagPageOnly: sidebar.tagOnly.contains(row.room)))
        }
        return RoomListPage(entries: entries, more: rows.count <= parameters.rowCount ? .complete : .available,
                            scope: try Self.scope(of: parameters.filter, facts: facts, in: snapshot), accountTags: tags)
    }

    /// The people a row draws for `face` (C28): a person's conversation its person, whose avatar its row shows; a group
    /// its first other member by user ID, whose avatar its glyph shows with the count, as Slack's group DMs do; each with
    /// that person's photo from their member event (`avatar_url`, also a left member's last one), so the row shows the
    /// same face as their messages.
    private static func people(
        of face: ConversationFace, in room: RoomId, own: UserId, facts: RoomFacts, snapshot: borrowing ReadTransaction
    ) throws(StoreFailure) -> DirectPeople
    {
        switch face {
        case .person(let user):
            return DirectPeople(peer: user, lead: nil, avatar: try photo(of: user, in: room, facts: facts, snapshot: snapshot), others: 1)
        case .group(let lead, let others):
            let stack = try stackMembers(of: room, lead: lead, own: own, facts: facts, snapshot: snapshot)
            return DirectPeople(
                peer: nil, lead: lead, avatar: try photo(of: lead, in: room, facts: facts, snapshot: snapshot), others: others, stack: stack)
        case .personNotKnown, .room:
            return .none
        }
    }

    /// A group's two stacked members (C28 rule 2, `MemberStackMembers`): the two most recent speakers among its current
    /// members, then its members by user ID from the lead, never the account; each with their photo (C-142).
    private static func stackMembers(
        of room: RoomId, lead: UserId, own: UserId, facts: RoomFacts, snapshot: borrowing ReadTransaction
    ) throws(StoreFailure) -> [StackMember] {
        guard case .interned(let nid) = try snapshot.lookup(room) else {
            return []
        }
        let current = try facts.members(of: room, in: snapshot).members
            .filter { $0.user != own && ($0.membership == .join || $0.membership == .invite) }.map(\.user)
        let byID = [lead] + current.filter { $0 != lead }.sorted { $0.rawValue < $1.rawValue }
        let members = Set(byID)
        let speakers = try snapshot.query(recentSpeakerQuery, FabricStore.Parameters(nid.value, Self.speakerWindow)).map(\.user).filter(members.contains)
        var stack: [StackMember] = []
        for user in MemberStackMembers.pick(recentSpeakers: speakers, joinedMembers: byID, ownUser: own) {
            stack.append(StackMember(user: user, photo: try photo(of: user, in: room, facts: facts, snapshot: snapshot)))
        }
        return stack
    }

    /// How many of a group's newest messages are read for its recent speakers.
    private static let speakerWindow: Int64 = 50

    /// The photo `user`'s member event in `room` names (`avatar_url`), nil without a valid one.
    private static func photo(of user: UserId, in room: RoomId, facts: RoomFacts, snapshot: borrowing ReadTransaction) throws(StoreFailure) -> MxcUri? {
        // The one picture rule of a person in a room (`RoomSummaryRead.memberAvatar`): their member event's, the last one
        // a person who left had, or the one stored for display of a sender only older history holds; so the row shows
        // the picture their messages, the header, the intro and search show.
        try RoomSummaryRead.memberAvatar(of: user, in: room, snapshot: snapshot)
    }

    /// Reads supplementary sections in their own order. A row fetched just for a tag or for unread counts
    /// does not leak into an expanded section ahead of that section's page.
    private static func sidebarRows(
        of rows: [RoomListRow], parameters: RoomListParameters, tags: [UserTag],
        in snapshot: borrowing ReadTransaction
    ) throws(StoreFailure) -> SidebarReadRows {
        let limit = parameters.rowCount
        var ordinary = Array(rows.prefix(limit))
        let space: RoomNid?
        switch parameters.filter {
        case .all: space = nil
        case .space(let id):
            guard case .interned(let nid) = try snapshot.lookup(id) else { return SidebarReadRows(rows: ordinary) }
            space = nid
        case .unread, .section, .people:
            return SidebarReadRows(rows: ordinary)
        }
        let count = Int64(limit)
        var known = Set(ordinary.map(\.room))
        var unreadOnly: Set<RoomId> = []
        if space != nil {
            let invitations = try snapshot.query(RoomListPageQuery.invitations, count)
            ordinary += invitations.filter { known.insert($0.room).inserted }
        }
        if rows.count > limit {
            if space == nil {
                let lowPriority = try snapshot.query(RoomListPageQuery.lowPriority, count)
                let notices = try snapshot.query(RoomListPageQuery.serverNotices, count + 1)
                ordinary += (lowPriority + notices).filter { known.insert($0.room).inserted }
            }
            if parameters.unreadRows {
                let unread: [RoomListRow]
                if let space {
                    unread = try snapshot.query(KeyedRoomListQuery.spaceUnread, FabricStore.Parameters(space.value, count))
                } else {
                    unread = try snapshot.query(RoomListPageQuery.unread, count)
                }
                let added = unread.filter { known.insert($0.room).inserted }
                unreadOnly = Set(added.map(\.room))
                ordinary += added
            }
        }
        if let room = parameters.revealedRoom, !known.contains(room) {
            let bindings = FabricStore.Parameters<String, Int64?>(room.rawValue, space?.value)
            if let joined = try snapshot.query(ConversationsSQL.joinedRoom, bindings).first {
                ordinary.append(joined)
                known.insert(room)
                unreadOnly.insert(room)
            }
        }
        var tagPages: [RoomId: [String: [UInt8]]] = [:]
        var tagOnly: [RoomListRow] = []
        for (name, group) in Dictionary(grouping: tags, by: \.displayName) {
            var candidates: [RoomListRow] = []
            for tag in group {
                if let space {
                    candidates += try UserTagReads.rooms(tagged: tag.name, inside: space, probe: count, in: snapshot)
                } else {
                    candidates += try UserTagReads.rooms(tagged: tag.name, probe: count, in: snapshot)
                }
            }
            let ranked = group.count == 1 ? candidates : candidates.sorted { $0.sortKey.lexicographicallyPrecedes($1.sortKey) }
            var seen: Set<RoomId> = []
            for row in ranked.filter({ seen.insert($0.room).inserted }).prefix(limit) {
                tagPages[row.room, default: [:]][name] = row.sortKey
                if known.insert(row.room).inserted { tagOnly.append(row) }
            }
        }
        let arranged = (ordinary + tagOnly).sorted { $0.sidebarOrder.lexicographicallyPrecedes($1.sidebarOrder) }
        return SidebarReadRows(rows: arranged, unreadOnly: unreadOnly, tags: tagPages, tagOnly: Set(tagOnly.map(\.room)))
    }

    /// What the list header names for `filter` (DESIGN.md 3.4.2): the whole account, or a space with its name, the
    /// first line of its topic and its sections (3.5.4).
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
        return .space(space, name: name, topic: topic?.isEmpty == false ? topic : nil, sections: try sections(of: space, in: snapshot))
    }

    /// The sections of `space`'s scope (DESIGN.md 3.5.4): the children it lists itself, then each direct subspace in
    /// its `m.space.child` order (`spaces.md`) with the rooms below it at every depth, so deeper subspaces flatten
    /// into the nearest section. A child is a subspace when its summary names it a space; one the account has not
    /// joined has no closure, and so no rooms.
    private static func sections(of space: RoomId, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> SpaceSectionsRead {
        let children = try SpaceChildren.ordered(of: space, in: snapshot)
        var subspaces: [SubspaceRead] = []
        var unjoined = 0
        for child in children {
            if case .interned(let nid) = try snapshot.lookup(child), case .known(let meta) = try RoomMetaStore.presence(of: nid, in: snapshot) {
                if meta.ownMembership != .joined, meta.ownMembership != .banned { unjoined += 1 }
            } else {
                unjoined += 1
            }
            guard case .summarised(let summary) = try RoomSummaryRead.summary(of: child, in: snapshot), summary.kind == .space else {
                continue
            }
            subspaces.append(SubspaceRead(space: child, name: summary.displayName, rooms: Set(try SpaceChildren.descendants(of: child, in: snapshot))))
        }
        return SpaceSectionsRead(children: Set(children), subspaces: subspaces, unjoined: unjoined)
    }

    /// As in Unreads, only show the text the current reader can actually see.
    private func startOfExchange(_ room: RoomId, with person: UserId, endingAt event: EventId, locale: Locale, in snapshot: borrowing ReadTransaction)
        throws(StoreFailure) -> [UserText]
    {
        let previous = try TranscriptRules.before(event, in: snapshot)
        guard !previous.isEmpty else { return [] }
        var rooms = MessageRooms(own: own)
        guard let info = try rooms.room(room, in: snapshot) else { return [] }
        let classifier = EventClassifier(account: own.user, thread: .main, serverNotices: info.notices,
                                         formatter: TimeFormatter(calendar: .autoupdatingCurrent, locale: locale))
        var earlier: [UserText] = []
        for id in previous {
            let source = try info.events.referenced(id, in: snapshot)
            guard case .shown(.message(let item)) = classifier.referenced(source), item.header.sender == person,
                  item.style == .text, item.header.edit != .editNotDecrypted else { break }
            switch item.header.authenticity {
            case .notEncrypted, .decrypted(.verified), .decrypted(.crossSignedUnverifiedUser): break
            default: return earlier.reversed()
            }
            let line = PlainProjection.line(of: VisibleText.shown(of: item.document), limit: 82)
            guard line != UserText("") else { break }
            earlier.append(line)
        }
        return earlier.reversed()
    }

    /// The items of `page`.
    package func build(_ page: RoomListPage, parameters: RoomListParameters, prior: RoomListOutput?) -> RoomListOutput {
        var items = page.entries.compactMap { Self.item($0, locale: parameters.locale) }
        RoomListItem.distinguishNames(in: &items, own: own.user)
        let scope: ListScopeTitle
        var sections = SpaceSections.none
        switch page.scope {
        case .account: scope = .account
        case .directMessages: scope = .directMessages
        case .space(let space, let name, let topic, let read):
            scope = .space(space, name: name.map { RoomTitle($0, locale: parameters.locale) }, topic: topic)
            sections = SpaceSections(
                children: read.children,
                subspaces: read.subspaces.map { SubspaceSection(space: $0.space, name: $0.name.map { RoomTitle($0, locale: parameters.locale) }, rooms: $0.rooms) },
                unjoined: read.unjoined)
        }
        return RoomListOutput(items: items, more: page.more, scope: scope, sections: sections, accountTags: page.accountTags)
    }

    /// The item of one entry; a row whose stored name does not decode is left out of this build (it is `corruptRow`
    /// for DC's repair), never shown with an invented name.
    private static func item(_ entry: RoomListEntry, locale: Locale) -> RoomListItem? {
        let row = entry.row
        switch entry.summary {
        case .summarised(let summary):
            return RoomListItem(
                id: row.room, section: row.section,
                title: entry.ownName.map(RoomTitle.plain) ?? DirectGroupTitle.title(summary.displayName, locale: locale, direct: entry.directMessageDate != nil),
                avatar: summary.avatar.map(RoomAvatar.media) ?? .none,
                preview: entry.standing == .knocked ? .requestSent : preview(of: summary, latest: entry.latest, inviter: entry.inviter, wait: entry.outgoingWait),
                badge: RoomBadge(row.unread),
                directness: entry.inferredDirect ? .direct : summary.directness, encryption: summary.encryption,
                sendQueue: row.sendQueue, health: row.health, kind: summary.kind,
                access: entry.access, alerts: entry.alerts, userTags: userTags(of: summary.tags), activity: summary.activity.timestamp,
                directMessageDate: entry.directMessageDate, standing: entry.standing,
                otherMembers: otherMembers(named: summary.displayName) ?? (entry.groupLead != nil ? entry.directOthers : nil), directPeer: entry.directPeer,
                groupLead: entry.groupLead, personAvatar: entry.personAvatar, face: entry.face,
                favourite: summary.tags.contains(.favourite), lowPriority: summary.tags.contains(.lowPriority), stack: entry.stack,
                peerAside: entry.peerAside, ownConversation: entry.ownName != nil, sidebarOrder: row.sidebarOrder, unreadBeyondPage: entry.unreadBeyondPage,
                pagedTags: entry.pagedTags, tagPageOnly: entry.tagPageOnly, addresses: entry.addresses, latest: summary.latest)
        case .notSummarised:
            guard let name = try? row.displayName.decoded() else {
                return nil
            }
            return RoomListItem(
                id: row.room, section: row.section, title: RoomTitle(name, locale: locale), avatar: .none,
                preview: entry.standing == .knocked ? .requestSent : entry.inviter.map(RoomPreview.invitation(from:)) ?? .none,
                badge: RoomBadge(row.unread), directness: .notDirect, encryption: .unknown, sendQueue: row.sendQueue, health: row.health,
                access: entry.access, alerts: entry.alerts, standing: entry.standing, sidebarOrder: row.sidebarOrder, unreadBeyondPage: entry.unreadBeyondPage,
                pagedTags: entry.pagedTags, tagPageOnly: entry.tagPageOnly)
        }
    }

    /// How many other members a room's title lists when it has no name (DC 10.2's heroes and the count after them).
    private static func otherMembers(named name: RoomDisplayName) -> Int? {
        if case .heroes(let names, let others) = name {
            return names.count + others
        }
        return nil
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

    /// The second line of a summarised room: who invited the account, for a pending invitation; never the text or
    /// media of a message from a device its owner has not cross-signed; what a latest membership change or call says.
    private static func preview(
        of summary: RoomSummaryRecord, latest: RoomPreview, inviter: InviterName?, wait: OutgoingListWait? = nil
    ) -> RoomPreview {
        if let inviter {
            return .invitation(from: inviter)
        }
        // A send that waits says why, whatever it says: for a suspension, or behind a message not sent (C-244).
        if let wait, case .outgoing(let transaction) = summary.latest {
            switch wait {
            case .suspended: return .waitingSuspended(transaction)
            case .behindNotSent: return .waitingBehindNotSent(transaction)
            }
        }
        return latest
    }
}

/// What the room list shows: a filter and how many rows.
nonisolated package struct RoomListParameters: Sendable, Hashable {
    package let filter: RoomListFilter
    /// The total number of rows revealed across pages. The store's limit for
    /// one page does not limit how many rooms the account can have.
    var rowCount: Int
    /// The locale titles are formatted in.
    package let locale: Locale
    /// Whether the sidebar needs the unread rooms its page has not reached: its Unread filter is on (DESIGN.md 3.5.7) or
    /// a section is collapsed, which still lists its unread rows (3.4.3). The read of the whole account, a space or the
    /// DMs view then adds them.
    package var unreadRows: Bool
    /// The joined room kept in its section while selected, even past the loaded page.
    package var revealedRoom: RoomId?

    /// Parameters from their parts.
    package init(filter: RoomListFilter, rows: PageRows, locale: Locale, unreadRows: Bool = false, revealedRoom: RoomId? = nil) {
        self.filter = filter
        self.rowCount = rows.value
        self.locale = locale
        self.unreadRows = unreadRows
        self.revealedRoom = revealedRoom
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
    package let more: PageMore
    /// The scope the filter names.
    package let scope: ListScope
    /// Tags available anywhere in this account, read in the same snapshot as the page.
    package let accountTags: [UserTag]
}

/// The scope a page was read in, as read: the whole account or a space with its stored name and topic.
nonisolated package enum ListScope: Sendable {
    /// The whole account.
    case account
    /// The DMs view: the account's direct conversations.
    case directMessages
    /// A space, its name when summarised, the first line of its topic and its sections.
    case space(RoomId, name: RoomDisplayName?, topic: String?, sections: SpaceSectionsRead)
}

/// A space scope's sections as read (`SpaceSections` before its names are titled).
nonisolated package struct SpaceSectionsRead: Sendable {
    package let children: Set<RoomId>
    /// Its direct subspaces, in its `m.space.child` order.
    package let subspaces: [SubspaceRead]
    /// Direct children the account has yet to join, excluding known bans.
    package let unjoined: Int

    /// The space sections and unjoined count from one snapshot.
    package init(children: Set<RoomId>, subspaces: [SubspaceRead], unjoined: Int = 0) {
        self.children = children
        self.subspaces = subspaces
        self.unjoined = unjoined
    }
}

/// A direct subspace as read.
nonisolated package struct SubspaceRead: Sendable {
    package let space: RoomId
    /// Its stored name.
    package let name: RoomDisplayName?
    /// The rooms below it, at every depth.
    package let rooms: Set<RoomId>
}

/// The sections a space scope adds to the Home list's (DESIGN.md 3.4.3 item 5, 3.5.4): Rooms holds the children the
/// space lists itself, and each direct subspace gets a section, in the space's `m.space.child` order, holding its
/// rooms and those of all its descendants. Empty outside a space scope.
nonisolated package struct SpaceSections: Sendable, Equatable {
    /// No space scope.
    package static let none = SpaceSections(children: [], subspaces: [])

    package let children: Set<RoomId>
    /// Its direct subspaces, in its order.
    package let subspaces: [SubspaceSection]
    /// Direct children the account has not joined and could explore in the space browser.
    package let unjoined: Int

    /// Sections from their parts.
    package init(children: Set<RoomId>, subspaces: [SubspaceSection], unjoined: Int = 0) {
        self.children = children
        self.subspaces = subspaces
        self.unjoined = unjoined
    }
}

/// One direct subspace of a space scope and the rooms its section holds.
nonisolated package struct SubspaceSection: Sendable, Equatable {
    package let space: RoomId
    /// Its title when summarised.
    package let name: RoomTitle?
    /// The rooms below it, at every depth.
    package let rooms: Set<RoomId>

    package init(space: RoomId, name: RoomTitle?, rooms: Set<RoomId>) {
        self.space = space
        self.name = name
        self.rooms = rooms
    }
}

/// The scope the list header names (DESIGN.md 3.4.2).
nonisolated package enum ListScopeTitle: Sendable, Equatable {
    /// The whole account: "Home".
    case account
    /// The DMs view: "Direct messages" (DESIGN.md 3.5.5).
    case directMessages
    /// A space: its title when known, and the first line of its topic.
    case space(RoomId, name: RoomTitle?, topic: String?)

    /// Whether this title and a requested filter name the same sidebar.
    package func matches(_ filter: RoomListFilter) -> Bool {
        switch (self, filter) {
        case (.account, .all), (.account, .unread), (.account, .section), (.directMessages, .people): true
        case (.space(let shown, _, _), .space(let wanted)): shown == wanted
        default: false
        }
    }
}

/// One row as read: DC's list row and the room's summary.
nonisolated package struct RoomListEntry: Sendable {
    package let row: RoomListRow
    package let summary: RoomSummaryLookup
    /// The preview after the current trust and sender checks.
    package let latest: RoomPreview
    /// Who may join the room.
    package let access: RoomAccessGlyph
    /// Whether its alerts are hidden.
    package let alerts: RowAlerts
    /// Who invited the account, for a pending invitation.
    package let inviter: InviterName?
    /// The row's standing: the page row's, or `knocked` for an Invitations row whose own membership is `knock`.
    package let standing: RoomListStanding
    /// The person of a one-to-one direct conversation, nil for any other room.
    package let directPeer: UserId?
    /// The first other member of a group direct conversation by user ID, nil for any other room.
    package var groupLead: UserId? = nil
    /// The photo of the person a direct conversation's row shows (the peer, or a group's first member), if they have one.
    package var personAvatar: MxcUri? = nil
    /// How many others a group direct conversation holds, joined or invited; nil for any other room.
    package var directOthers: Int? = nil
    /// The server of a one-to-one conversation's person from another server whose name looks like that of someone the
    /// account shares a conversation with (`PersonAsides.lookAlike`), shown dimmed after the name; nil otherwise.
    package var peerAside: ServerName? = nil
    package var addresses: [RoomAlias] = []
    /// Who the row is drawn as (`ConversationFaces`).
    package var face: ConversationFace = .room
    /// The timestamp selected by the DMs page query.
    package var directMessageDate: DirectMessageDate? = nil
    /// Why the room's own latest message waits, when it waits for a suspension or behind a message not sent (C-244).
    package var outgoingWait: OutgoingListWait? = nil
    /// A group direct conversation's two stacked members (C-142).
    package var stack: [StackMember] = []
    /// The account's name when the row is the account's own conversation, which it is named by; nil for any other room.
    package var ownName: UserText? = nil
    /// The sidebar recognizes an unmarked one-to-one conversation.
    package var inferredDirect = false
    /// This room is present only through the collapsed or unread sections' supplemental read.
    package var unreadBeyondPage = false
    package var pagedTags: [String: [UInt8]]? = nil
    package var tagPageOnly = false
}

private nonisolated struct SidebarReadRows {
    let rows: [RoomListRow]
    var unreadOnly: Set<RoomId> = []
    var tags: [RoomId: [String: [UInt8]]]? = nil
    var tagOnly: Set<RoomId> = []
}

/// The people a direct conversation's row draws: its one other person, or a group's first other member, with that
/// person's photo and the number of others.
nonisolated struct DirectPeople: Sendable, Equatable {
    /// The one other person of a one-to-one conversation.
    let peer: UserId?
    /// The first other member of a group conversation by user ID.
    let lead: UserId?
    /// The shown person's photo.
    var avatar: MxcUri? = nil
    /// The others, joined or invited.
    var others: Int? = nil
    /// A group's two stacked members.
    var stack: [StackMember] = []

    /// No one known.
    static let none = DirectPeople(peer: nil, lead: nil)
}

/// What the room list's builder produces.
nonisolated package struct RoomListOutput: Sendable {
    /// The items, in list order.
    package let items: [RoomListItem]
    /// Whether more rows exist beyond the limit.
    package let more: PageMore
    /// The scope the list header names.
    package let scope: ListScopeTitle
    /// A space scope's own children and subspace sections; `.none` elsewhere.
    package let sections: SpaceSections
    /// Tags available anywhere in this account, from the page’s snapshot.
    package let accountTags: [UserTag]
}

/// Whether a paged list (rooms, members) holds every row of its query.
nonisolated package enum PageMore: Sendable, Equatable {
    /// More rows follow; the view asks for them when it scrolls near the end.
    case available
    /// Every row is loaded.
    case complete
}
