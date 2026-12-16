package import FabricCore
package import FabricStore
internal import FabricSync
internal import Observation
internal import Foundation

/// A room's member list (ES 1.8.2 inspector; DC 9.3): joined then invited members with their names alone and asides,
/// paged; the requests to join (`knock`) apart, since they lead the list; how many members are invited and how many
/// ask to join, so a paged list counts every group in full; whether the list is complete; and the room's pending
/// third-party invitations (`PendingThirdPartyInvites`), which the full list shows in its Invited group.
///
/// A lazily loaded room's list is partial, and it says so: the model carries DC's `Completeness`, so the view labels
/// the list "loading all members" instead of presenting a partial list as the room's members (STARTUP-09,
/// `partialMemberListIsLabelledPartial`). It also fetches on open (DC 9.3): the first read that finds the list partial
/// asks `loading` once for the room's whole list, and the members then arrive through the feed like any change
/// (`openingAPartialMemberListLoadsAllMembers`). Updates arrive through the per-frame pipeline like every list.
///
/// ```swift
/// let members = MemberListModel(room: room, own: account, reader: pool, feed: feed, scheduler: scheduler, loading: surface.memberLoading)
/// if case .partial = members.coverage { showLoadingAllMembers() }
/// ```
package final class MemberListModel: Observable {
    /// The rows a page grows by.
    package static let pageRows = 200

    /// The room.
    package let room: RoomId
    /// The live query.
    private let query: LiveQuery<MemberListDefinition>
    /// Observation bookkeeping.
    private let registrar = ObservationRegistrar()
    /// What the list shows.
    private var storedContent = MemberListContent.loading
    /// Callers of `firstRead()` waiting for the first application.
    private var firstReadWaiters: [TrackedResumer<Void, Never>] = []
    /// Asks for the room's whole member list.
    private let loading: any MemberListLoading
    /// Whether this model asked for the whole list yet.
    private var loadRequest = MemberLoadRequest.notAsked
    /// The request's task.
    private let tasks: ModelTasks

    /// The member list of `room` as the account `own` sees it (nil names no account, which gives only exact namesakes
    /// their aside), asking `loading` for the whole list when the first read finds it partial.
    package init(
        room: RoomId, own: UserId?, reader: any SnapshotReading, feed: ChangeFeed, scheduler: any FrameScheduling, loading: any MemberListLoading
    ) {
        tasks = ModelTasks(census: feed.census)
        self.room = room
        self.loading = loading
        query = LiveQuery(
            definition: MemberListDefinition(own: own), parameters: MemberListParameters(room: room, rows: PageRows(clamping: Self.pageRows)),
            reader: reader, feed: feed, scheduler: scheduler)
        query.start { [weak self] application in
            self?.applied(application)
        }
    }

    /// What the list shows.
    package var content: MemberListContent {
        registrar.access(self, keyPath: \.content)
        return storedContent
    }

    /// Whether the shown list is the room's complete member list.
    package var coverage: MemberListCoverage {
        switch content {
        case .loaded(let output), .failedKeeping(let output, _): output.coverage
        case .loading, .failed: .notLoaded
        }
    }

    /// Whether this model asked for the room's whole member list (tests and diagnostics).
    package var wholeListRequest: MemberLoadRequest {
        loadRequest
    }

    /// The query's counts (tests and diagnostics).
    package var statistics: LiveQueryStatistics {
        query.statistics
    }

    /// The number of requests for the whole list still being recorded: one from the first partial read until
    /// `loading` returns (tests and diagnostics), so a driver knows when the ask, if any, is in the account's inbox.
    package var runningTasks: Int {
        tasks.count
    }

    /// The store version the shown list was read at (tests and diagnostics), so a driver can tell whether the list
    /// shows a commit it knows of.
    package var shownVersion: ShownVersion {
        query.shownVersion
    }

    /// Reads the list again at the next frame though no commit asked for it (tests and diagnostics: a driver that knows
    /// a store version gets a read at or after it, whichever commits touched the list).
    package func refresh() {
        query.refresh()
    }

    /// Grows the page when more members exist.
    package func loadMore() {
        guard case .loaded(let output) = storedContent, case .available = output.more else {
            return
        }
        let current = query.parameters
        query.update(MemberListParameters(room: current.room, rows: current.rows.growing(by: Self.pageRows), leading: current.leading, filter: current.filter))
    }

    /// Lists only the members `text` finds (Find members, 3.13.5): those whose name, user ID or user ID's localpart, or a
    /// word of them, starts with it, ignoring case and diacritics, as a mention completion matches; every member again
    /// for empty text. The page starts again from its first rows.
    package func find(_ text: String) {
        let filter = MemberFilter(text)
        let current = query.parameters
        guard current.filter != filter else {
            return
        }
        query.update(MemberListParameters(room: current.room, rows: PageRows(clamping: Self.pageRows), leading: current.leading, filter: filter))
    }

    /// Returns once the list's first read was applied, loaded or failed; at once when it was. A surface that shows the
    /// list waits for it before it appears, so its first frame shows the people instead of an empty list that fills a
    /// moment later (the owner, 18 November: "the app seems to be full of these flickers"). The wait is a tracked one:
    /// its task counts as parked while the read waits for its frame, so a clock or a scene that runs frames at rest
    /// still reaches rest and runs them; cancelling the caller ends it.
    package func firstRead() async {
        guard case .loading = storedContent else {
            return
        }
        await TrackedContinuation.wait(endingOnCancelWith: ()) { resumer in firstReadWaiters.append(resumer) }
    }

    /// The joined members the list leads with, read whatever page holds them (`MemberListOutput.leading`): the Members
    /// tab's creators, admins and moderators, which the page's user-ID order would otherwise leave on a later page.
    package func lead(_ users: [UserId]) {
        let current = query.parameters
        guard current.leading != users else {
            return
        }
        query.update(MemberListParameters(room: current.room, rows: current.rows, leading: users, filter: current.filter))
    }

    /// Takes one application of the query.
    private func applied(_ application: QueryApplication<MemberListOutput>) {
        let next: MemberListContent =
            switch (application, storedContent) {
            case (.output(let output, _), _): .loaded(output)
            case (.failure(let failure), .loaded(let output)), (.failure(let failure), .failedKeeping(let output, _)):
                .failedKeeping(output, failure)
            case (.failure(let failure), .loading), (.failure(let failure), .failed): .failed(failure)
            }
        registrar.withMutation(of: self, keyPath: \.content) {
            storedContent = next
        }
        let waiting = firstReadWaiters
        firstReadWaiters.removeAll()
        for waiter in waiting {
            _ = waiter.resume(returning: ())
        }
        if case .loaded(let output) = next, case .partial = output.coverage, case .notAsked = loadRequest {
            loadRequest = .asked
            let loading = self.loading
            let room = self.room
            tasks.spawn {
                await loading.loadAllMembers(of: room)
            }
        }
    }
}

/// Asks the account's owner for a room's whole member list (DC 9.3 "fetch on open"; spec "Lazy-loading room members"):
/// the composition submits `sync.loadMembers`, which the owner runs unless the list is already complete or a loading
/// of the room is live. The member list asks when it opens on a partial list, the composer when a mention completion
/// starts in a partial room.
package protocol MemberListLoading: Sendable {
    /// Requests `room`'s whole member list; returns once the request is recorded (or could not be).
    func loadAllMembers(of room: RoomId) async
}

/// Whether a member list asked for its room's whole list.
nonisolated package enum MemberLoadRequest: Sendable, Equatable {
    /// Not yet: no read found the list partial.
    case notAsked
    /// Asked once; the members arrive through the feed.
    case asked
}

/// The member list's live query: the page, the coverage and the pending third-party invitations in one snapshot, rebuilt
/// when the room's membership, its names or its state (third-party invitations and the tokens that bind them) change.
nonisolated package struct MemberListDefinition: LiveQueryDefinition {
    /// The account the list is read for, whose server decides who is from elsewhere (`PersonAsides.inConversation`).
    package let own: UserId?

    /// The definition for the account `own`.
    package init(own: UserId?) {
        self.own = own
    }

    /// Membership, the summary projection's member names, and room state for the third-party invitations.
    package var interest: Set<InputKind> {
        [.membership, .summary, .roomState]
    }

    /// Changes inside the list's room concern it.
    package func touches(_ changes: DirtySet, parameters: MemberListParameters) -> Bool {
        ChangeMatch.touches(changes, kinds: interest, room: parameters.room)
    }

    /// The page and the coverage.
    package func read(_ parameters: MemberListParameters, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> MemberListPage {
        try read(parameters, prior: .nothingShown, in: snapshot)
    }

    /// Pass along only the previous search in this live list. Reuse is checked against the current read below.
    package func read(
        _ parameters: MemberListParameters, prior: Prior<MemberListOutput>, in snapshot: borrowing ReadTransaction
    ) throws(StoreFailure) -> MemberListPage {
        guard case .interned(let nid) = try snapshot.lookup(parameters.room),
            let coverage = try snapshot.query(MemberListSQL.roomCoverage, nid.value).first
        else {
            return MemberListPage(
                members: [], knocking: [], completeness: .partial(.notYetLoaded), present: .notCounted, invited: 0, knocks: 0, more: .complete,
                pendingInvites: try PendingThirdPartyInvites.read(of: parameters.room, in: snapshot))
        }
        let limit = try parameters.rows.limit()
        if !parameters.filter.isEmpty {
            return try found(parameters, prior: prior, limit: limit.value, room: nid.value, completeness: coverage.completeness, in: snapshot)
        }
        let rows = try snapshot.query(MemberPageQuery.present, FabricStore.Parameters(nid.value, limit.probe))
        let page = Array(rows.prefix(limit.value))
        let knocking = try snapshot.query(MemberPageQuery.knocking, FabricStore.Parameters(nid.value, Int64(limit.value)))
        var leading: [MemberListItem] = []
        for user in parameters.leading {
            if let row = try snapshot.query(MemberListSQL.joinedLeads, FabricStore.Parameters(nid.value, user.rawValue)).first {
                leading.append(try MemberListItem(row: row, room: parameters.room, own: own, in: snapshot))
            }
        }
        let invited = try snapshot.query(MemberListSQL.membershipShare, FabricStore.Parameters(nid.value, Membership.invite.rawValue)).first ?? 0
        let knocks = try snapshot.query(MemberListSQL.membershipShare, FabricStore.Parameters(nid.value, Membership.knock.rawValue)).first ?? 0
        return MemberListPage(
            members: try Self.items(page, room: parameters.room, own: own, in: snapshot),
            knocking: try Self.items(knocking, room: parameters.room, own: own, in: snapshot),
            completeness: coverage.completeness,
            present: coverage.present.map(MemberCount.counted) ?? .notCounted, invited: Int(invited), knocks: Int(knocks),
            more: rows.count > limit.value ? .available : .complete, pendingInvites: try PendingThirdPartyInvites.read(of: parameters.room, in: snapshot),
            leading: leading)
    }

    /// The items of `rows`.
    private static func items(_ rows: [MemberPageRow], room: RoomId, own: UserId?, in snapshot: borrowing ReadTransaction)
        throws(StoreFailure) -> [MemberListItem]
    {
        var items: [MemberListItem] = []
        items.reserveCapacity(rows.count)
        for row in rows {
            items.append(try MemberListItem(row: row, room: room, own: own, in: snapshot))
        }
        return items
    }

    /// The page of the members `parameters.filter` finds: the room's joined, invited and knocking members read in full
    /// (the index seek on the room's memberships, as an `@` completion reads its members) and matched here, every group
    /// counted by its matches.
    private func found(
        _ parameters: MemberListParameters, prior: Prior<MemberListOutput>, limit: Int, room: Int64, completeness: Completeness, in snapshot: borrowing ReadTransaction
    ) throws(StoreFailure) -> MemberListPage {
        let filter = parameters.filter
        let rows: [MemberPageRow]
        if case .shown(let previous) = prior, let source = previous.searchRows,
            source.room == parameters.room, source.version == snapshot.version
        {
            rows = source.members
        } else {
            rows = try snapshot.query(MemberPageQuery.present, FabricStore.Parameters(room, Int64.max))
        }
        let present = rows.filter { filter.matches($0) }
        let knocking = try snapshot.query(MemberPageQuery.knocking, FabricStore.Parameters(room, Int64.max)).filter { filter.matches($0) }
        var leading: [MemberListItem] = []
        for user in parameters.leading {
            if let row = try snapshot.query(MemberListSQL.joinedLeads, FabricStore.Parameters(room, user.rawValue)).first, filter.matches(row) {
                leading.append(try MemberListItem(row: row, room: parameters.room, own: own, in: snapshot))
            }
        }
        let invited = present.filter { $0.membership == .invite }.count
        var page = MemberListPage(
            members: try Self.items(Array(present.prefix(limit)), room: parameters.room, own: own, in: snapshot),
            knocking: try Self.items(Array(knocking.prefix(limit)), room: parameters.room, own: own, in: snapshot),
            completeness: completeness, present: .counted(Int64(present.count)), invited: invited, knocks: knocking.count,
            more: present.count > limit ? .available : .complete,
            pendingInvites: try PendingThirdPartyInvites.read(of: parameters.room, in: snapshot), leading: leading)
        // Keep a single room's rows while Find is in use. An unfiltered page releases them.
        // A larger roster is still searched in full, without extending the life of the array.
        if rows.count <= MemberSearchRows.limit {
            page.searchRows = MemberSearchRows(room: parameters.room, version: snapshot.version, members: rows)
        }
        return page
    }

    /// The items and their diff.
    package func build(_ page: MemberListPage, parameters: MemberListParameters, prior: Prior<MemberListOutput>) -> MemberListOutput {
        let diff: ListDiff =
            switch prior {
            case .nothingShown: .inserting(count: page.members.count)
            case .shown(let shown): ListDiffer.diff(from: shown.items, to: page.members)
            }
        let coverage: MemberListCoverage =
            switch page.completeness {
            case .complete: .complete
            case .partial(let reason): .partial(reason)
            }
        var output = MemberListOutput(
            items: page.members, knocking: page.knocking, diff: diff, coverage: coverage, present: page.present, invited: page.invited, knocks: page.knocks,
            more: page.more, pendingInvites: page.pendingInvites, leading: page.leading, filter: parameters.filter)
        output.searchRows = page.searchRows
        return output
    }
}

/// What the member list shows: a room and how many rows.
nonisolated package struct MemberListParameters: Sendable, Equatable {
    /// The room.
    package let room: RoomId
    /// How many members to read.
    package let rows: PageRows
    /// The joined members read whatever page holds them.
    package let leading: [UserId]
    /// The members listed: those Find members finds, every member while empty.
    package let filter: MemberFilter

    /// Parameters of `rows` members of `room`, besides the joined members of `leading`, of those `filter` finds.
    package init(room: RoomId, rows: PageRows, leading: [UserId] = [], filter: MemberFilter = MemberFilter("")) {
        self.room = room
        self.rows = rows
        self.leading = leading
        self.filter = filter
    }
}

/// The text Find members typed (3.13.5), folded as a mention completion folds it: a member matches when their name,
/// user ID or user ID's localpart, or a word of the name or localpart, starts with it, ignoring case and diacritics.
nonisolated package struct MemberFilter: Sendable, Hashable {
    /// The typed text without case and diacritics, its surrounding spaces trimmed.
    package let folded: String

    /// The filter of `text`.
    package init(_ text: String) {
        folded = MentionCandidates.fold(text.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// Whether every member is listed.
    package var isEmpty: Bool {
        folded.isEmpty
    }

    /// Whether `row`'s member is found.
    func matches(_ row: MemberPageRow) -> Bool {
        if let name = row.name, MentionCandidates.matches(folded, in: name) { return true }
        return MentionCandidates.matches(folded, user: row.user)
    }
}

/// The rows this list decoded for its last nonempty filter. Requests to join can include arbitrary
/// notes and are read afresh, as are leading roles and third-party invitations.
nonisolated private struct MemberSearchRows: Sendable {
    /// The most members retained by the open sheet.
    static let limit = 16_384
    /// The current list's room and exact store snapshot.
    let room: RoomId
    let version: StoreVersion
    /// Joined and invited members, in display order.
    let members: [MemberPageRow]
}

/// One snapshot's members.
nonisolated package struct MemberListPage: Sendable {
    /// The page's members.
    package let members: [MemberListItem]
    /// The members asking to join, up to a page of them.
    package let knocking: [MemberListItem]
    /// Whether the store's member list is complete.
    package let completeness: Completeness
    /// Joined and invited members.
    package let present: MemberCount
    /// Invited members, all of them.
    package let invited: Int
    /// Members asking to join, all of them.
    package let knocks: Int
    /// Whether more members follow the page.
    package let more: PageMore
    /// The room's pending third-party invitations.
    package let pendingInvites: PendingThirdPartyInvites
    /// The joined members the parameters lead with, in their order, wherever the page reaches.
    package var leading: [MemberListItem] = []
    /// The rows the next filter may reuse if this snapshot is still current.
    fileprivate var searchRows: MemberSearchRows?
}

/// One member as the list shows it.
nonisolated package struct MemberListItem: Sendable, Identifiable, Equatable {
    /// The member.
    package let id: UserId
    /// Joined or invited.
    package let membership: Membership
    /// The member's label.
    package let label: SenderLabel
    /// The member's avatar.
    package let avatar: RoomAvatar
    /// What the row shows dimmed beside the name: the user ID while another member in the room now has exactly the
    /// member's name, else the server of someone from another server whose name looks like someone the account knows
    /// (`PersonAsides.inConversation`).
    package var aside: PersonAside? = nil

    /// The stored time of a request to join, if applicable.
    package let requestedAt: ServerInstant?
    /// The request's reason as supplied by the person.
    package let requestReason: UserText?

    /// The item of a page row, named alone (`PersonName`), with the aside `snapshot` gives a member the room tells apart
    /// from another (the stored name carries their user ID) or, for the account `own`, a named member from another
    /// server; a member of the account's server whose stored name carries no user ID has none, so it is not read.
    init(row: MemberPageRow, room: RoomId, own: UserId?, in snapshot: borrowing ReadTransaction) throws(StoreFailure) {
        id = row.user
        membership = row.membership
        label = row.name.map { .named(UserText(PersonName.alone($0))) } ?? .userId(row.user)
        if let name = row.name {
            let namesake = name.hasSuffix(" (\(row.user.rawValue))")
            let elsewhere = own.map { $0.server != row.user.server } ?? false
            if namesake || elsewhere {
                aside = try PersonAsides.inConversation(of: row.user, in: room, own: own, store: snapshot)
            }
        }
        avatar = row.avatar.map(RoomAvatar.media) ?? .none
        requestedAt = row.requestedAt
        requestReason = row.requestReason
    }

    /// An item of these parts, with the original time and reason for a request to join when available.
    package init(
        id: UserId, membership: Membership, label: SenderLabel, avatar: RoomAvatar,
        requestedAt: ServerInstant? = nil, requestReason: UserText? = nil
    ) {
        self.id = id
        self.membership = membership
        self.label = label
        self.avatar = avatar
        self.requestedAt = requestedAt
        self.requestReason = requestReason
    }
}

/// The count of joined and invited members.
nonisolated package enum MemberCount: Sendable, Equatable {
    /// This many, the user included.
    case counted(Int64)
    /// No count row exists yet.
    case notCounted
}

/// What the member list's builder produces.
nonisolated package struct MemberListOutput: Sendable {
    /// The members.
    package let items: [MemberListItem]
    /// The members asking to join, up to a page of them, which `items` leaves out.
    package let knocking: [MemberListItem]
    /// The change from the members shown before.
    package let diff: ListDiff
    /// Whether the list is complete.
    package let coverage: MemberListCoverage
    /// Joined and invited members.
    package let present: MemberCount
    /// Invited members, all of them, whether or not the page reached them.
    package let invited: Int
    /// Members asking to join, all of them.
    package let knocks: Int
    /// Whether more members follow.
    package let more: PageMore
    /// The room's pending third-party invitations, for the Invited group.
    package let pendingInvites: PendingThirdPartyInvites
    /// The joined members the list leads with (`MemberListModel.lead(_:)`), whether or not the page reached them; the
    /// page holds them too when it reaches them.
    package let leading: [MemberListItem]
    /// The filter that produced these rows, even while another query is running.
    package let filter: MemberFilter
    /// The previous search, scoped to this list.
    fileprivate var searchRows: MemberSearchRows?

    /// An output of these parts.
    package init(
        items: [MemberListItem], knocking: [MemberListItem] = [], diff: ListDiff, coverage: MemberListCoverage, present: MemberCount, invited: Int = 0,
        knocks: Int = 0, more: PageMore, pendingInvites: PendingThirdPartyInvites, leading: [MemberListItem] = [], filter: MemberFilter = MemberFilter("")
    ) {
        self.items = items
        self.knocking = knocking
        self.diff = diff
        self.coverage = coverage
        self.present = present
        self.invited = invited
        self.knocks = knocks
        self.more = more
        self.pendingInvites = pendingInvites
        self.leading = leading
        self.filter = filter
    }
}

/// Whether a shown member list is the room's complete list (backbone 5.5; STARTUP-09).
nonisolated package enum MemberListCoverage: Sendable, Equatable {
    /// Nothing is shown yet.
    case notLoaded
    /// The complete list.
    case complete
    /// Partial for this reason: labelled "loading all members", never shown as the room's members.
    case partial(UnknownReason)
}

/// What the member list shows.
package enum MemberListContent {
    /// The first read has not finished.
    case loading
    /// A page.
    case loaded(MemberListOutput)
    /// The last read failed; the page before stays shown.
    case failedKeeping(MemberListOutput, StoreFailure)
    /// The first read failed.
    case failed(StoreFailure)
}
