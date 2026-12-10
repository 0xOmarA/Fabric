package import FabricCore
package import FabricE2EE
package import FabricStore
package import FabricSync
internal import Observation

/// The threads of a room (ES 1.8.2 inspector "threads"; DC 8.5), or the threads the account took part in across its
/// rooms (Slack's Threads view, which the Home list's Threads link opens): each root with its reply count and whether
/// the user took part, most recently active first (by the time of its newest reply, as Slack's Threads view), rebuilt
/// from DC's thread summaries through the per-frame pipeline. Opening one shows its timeline (`TimelineModel` with
/// `.thread(root:)`).
///
/// The store knows only the threads whose replies sync or pagination brought, so a room's model asks the server's thread
/// list (`history`) when it starts, page after page until it fetched a page of rows (`pageRows`) or the server has no
/// more; each page commits roots and their latest replies, and the live query shows them. A request that cannot be
/// made (another process owns the account) or fails ends the fetch; the store's threads stay shown. The account's
/// threads across its rooms are the store's alone: the server lists threads one room at a time.
///
/// A thread exists once one reply is known, so a late joiner's thread can lack its root: the root shows as a
/// placeholder and the model asks the account's `EventLoader` for it (C89, DC 8.8); the fetched root arrives as a
/// commit and replaces the placeholder at the next frame, and a remembered `notFound` or `forbidden` says so. The fetches
/// run in `MissingEventFetches`, in the background: no read waits on one, and a fetch that could not be answered is tried
/// again at the best-effort backoff (capped at 600 s), so a root is never left missing for good while the list shows its
/// thread and never asked for in a flood; the loader's retry instants still decide whether a request goes out.
///
/// Ignored users are hidden at read time (DC 9.9, `ignore_users.md`): a thread whose root an ignored user sent is not
/// listed (a root the store lacks stays listed until it is fetched), a thread whose every reply an ignored user sent has
/// no shown reply and is not listed, and the order is the newest shown reply's time, so an ignored user's reply never
/// moves a thread up. A change of the ignore list marks account data at the rooms shared with the user, which re-reads the list.
///
/// ```swift
/// let threads = ThreadListModel(
///     room: room, own: device, reader: pool, feed: feed, scheduler: scheduler, formatter: formatter, history: surface.threads,
///     events: surface.events, clock: time.continuous)
/// ```
package final class ThreadListModel: Observable {
    /// The threads a page holds.
    package static let pageRows = 100
    /// The threads the account's page across its rooms holds: its most recently active.
    package static let participatedPageRows = 50

    /// Which threads the list reads.
    package let scope: ThreadListScope
    /// The room, for one room's list; nil for the threads the account took part in across its rooms.
    package var room: RoomId? {
        if case .room(let room) = scope { room } else { nil }
    }
    /// The live query.
    private let query: LiveQuery<ThreadListDefinition>
    /// The fetches of the roots the store lacks.
    private let fetches: MissingEventFetches
    /// The loader of missing roots and of mentioned people.
    private let events: any EventFetching
    /// The mentioned people asked for, each once (`resolveMentioned`).
    private var askedMentioned: Set<UserId> = []
    /// Observation bookkeeping.
    private let registrar = ObservationRegistrar()
    /// The server thread-list fetch.
    private let tasks: ModelTasks
    /// The threads shown.
    private var storedThreads: ThreadListContent = .loading
    /// How the server thread-list fetch stands.
    private var storedFetch: ThreadFetch = .fetching
    private var defersHistory: Bool

    /// The threads of `room`, fetching the server's thread list through `history` and missing roots through `events`,
    /// waiting between a failed root fetch's tries on `clock`.
    package convenience init(
        room: RoomId, own: OwnDevice, reader: any SnapshotReading, feed: ChangeFeed, scheduler: any FrameScheduling, formatter: TimeFormatter,
        history: any ThreadHistoryRequesting, events: any EventFetching, clock: any Clock<Duration>, cardReplies: Int = 0
    ) {
        self.init(
            scope: .room(room), own: own, reader: reader, feed: feed, scheduler: scheduler, formatter: formatter, history: history, events: events,
            clock: clock, cardReplies: cardReplies)
    }

    /// The threads of `scope`: a room's, fetching the server's thread list through `history`, or the account's across its
    /// rooms, from the store alone (`history` unused); missing roots come through `events`, a failed root fetch's tries
    /// waiting on `clock`.
    package init(
        scope: ThreadListScope, own: OwnDevice, reader: any SnapshotReading, feed: ChangeFeed, scheduler: any FrameScheduling, formatter: TimeFormatter,
        history: (any ThreadHistoryRequesting)?, events: any EventFetching, clock: any Clock<Duration>, cardReplies: Int = 0,
        defersHistory: Bool = false
    ) {
        tasks = ModelTasks(census: feed.census)
        self.scope = scope
        self.defersHistory = defersHistory
        fetches = MissingEventFetches(events: events, clock: clock, census: feed.census)
        self.events = events
        let rows = scope == .participated ? Self.participatedPageRows : Self.pageRows
        query = LiveQuery(
            definition: ThreadListDefinition(own: own),
            parameters: ThreadListParameters(scope: scope, rows: PageRows(clamping: rows), formatter: formatter, cardReplies: cardReplies),
            reader: reader,
            feed: feed, scheduler: scheduler)
        query.start(readImmediately: cardReplies > 0) { [weak self] application in
            self?.applied(application)
        }
        if !defersHistory {
            beginHistory(through: history)
        }
    }

    /// Starts the server work for a locally prepared list when it is opened.
    package func openPrepared(through history: any ThreadHistoryRequesting) {
        guard defersHistory else { return }
        defersHistory = false
        if case .loaded(let output) = storedThreads {
            resolve(output)
        }
        beginHistory(through: history)
    }

    private func beginHistory(through history: (any ThreadHistoryRequesting)?) {
        guard let room, let history else {
            storedFetch = .complete(pages: 0)
            return
        }
        tasks.spawn { [weak self] in
            let ended = await Self.fetchServerThreads(of: room, through: history)
            self?.fetched(ended)
        }
    }

    /// Repeats a transient failed local read without issuing another server request.
    package func retryRead() {
        guard storedThreads.canRetryRead else {
            return
        }
        query.refresh()
    }

    /// How the server thread-list fetch stands.
    package var fetch: ThreadFetch {
        registrar.access(self, keyPath: \.fetch)
        return storedFetch
    }

    /// The tasks the model owns (tests check none outlives it).
    package var runningTasks: Int {
        tasks.count + fetches.runningTasks + query.runningTasks
    }

    /// How many fetches of missing roots were asked of the loader, retries included (tests).
    package var rootFetchesAsked: Int {
        fetches.asked
    }

    /// The threads shown.
    package var content: ThreadListContent {
        registrar.access(self, keyPath: \.content)
        return storedThreads
    }

    /// The formatter the list's times are written with.
    package var formatter: TimeFormatter {
        query.parameters.formatter
    }

    /// The query's counts (tests and diagnostics).
    package var statistics: LiveQueryStatistics {
        query.statistics
    }

    /// The store version the shown threads were read at (tests wait for the read a commit asked for).
    package var shownVersion: ShownVersion {
        query.shownVersion
    }

    /// The replies a Threads tab card adds each time its "Show N more replies" is pressed.
    package static let expansionStep = 50

    /// "Show N more replies" on `root`'s card (R8, as Slack's Threads view expands a thread in place): the card shows up
    /// to `expansionStep` more of the thread's replies, older ones above those it shows, read from the store; nothing is
    /// asked of the server, sent or marked read. Answers whether the card expands: not when the list does not show the
    /// thread, its card shows every reply, or the thread has no stored order yet (never opened; its card shows its newest
    /// reply read by ID), where only the thread card's seeding can bring the older replies.
    @discardableResult
    package func showMoreReplies(of root: EventId) -> Bool {
        let parameters = query.parameters
        guard parameters.cardReplies > 0, let card = storedThreads.cards.first(where: { $0.id == root }), card.hidden > 0, card.ordered else {
            return false
        }
        let shown = parameters.replies(of: root)
        query.update(parameters.showing(shown + Self.expansionStep, repliesOf: root))
        return true
    }

    /// Fetches the server's thread list of `room` from its most recently active thread, one page at a time, until a
    /// page of rows was fetched, the server has no further page, or a request ends without a page; returns how it
    /// ended.
    private static func fetchServerThreads(of room: RoomId, through history: any ThreadHistoryRequesting) async -> ThreadFetch {
        var token: PaginationToken?
        var roots = 0
        var pages = 0
        while !Task.isCancelled {
            let result = await history.threadList(of: room, from: token)
            guard case .stored(let page) = result else {
                return .stopped(result)
            }
            pages += 1
            roots += page.roots.count
            guard let next = page.next, !page.roots.isEmpty, roots < pageRows else {
                return .complete(pages: pages)
            }
            token = next
        }
        return .fetching
    }

    /// Records how the fetch ended.
    private func fetched(_ ended: ThreadFetch) {
        registrar.withMutation(of: self, keyPath: \.fetch) {
            storedFetch = ended
        }
    }

    /// Takes one application.
    private func applied(_ application: QueryApplication<ThreadListOutput>) {
        let next: ThreadListContent =
            switch (application, storedThreads) {
            case (.output(let output, _), _): .loaded(output)
            case (.failure(let failure), .loaded(let output)), (.failure(let failure), .failedKeeping(let output, _)):
                .failedKeeping(output, failure)
            case (.failure(let failure), .loading), (.failure(let failure), .failed): .failed(failure)
            }
        registrar.withMutation(of: self, keyPath: \.content) {
            storedThreads = next
        }
        if !defersHistory, case .loaded(let output) = next {
            resolve(output)
        }
    }

    private func resolve(_ output: ThreadListOutput) {
        fetchMissingRoots(of: output.items)
        resolveMentioned(output.unknownMentioned)
    }

    /// Asks the loader, once per person, for the people the cards mention of whom the store holds nothing, each in the
    /// room whose card mentions them.
    private func resolveMentioned(_ people: [RoomId: [UserId]]) {
        for (room, users) in people {
            let fresh = users.filter { askedMentioned.insert($0).inserted }
            guard !fresh.isEmpty else {
                continue
            }
            let events = self.events
            tasks.spawn {
                await events.resolveMentioned(fresh, in: room)
            }
        }
    }

    /// Hands the roots the store lacks and that may still be fetched to the fetches, which start what is new and stop
    /// what is no longer listed (DC 8.8); a root arrives as a commit, which reads the list again.
    private func fetchMissingRoots(of items: [ThreadListItem]) {
        fetches.want(
            Set(items.compactMap { item in
                guard case .missing(let missing) = item.root, missing.needsFetch else {
                    return nil
                }
                return PinnedEventReference(room: item.room, event: item.id)
            }))
    }
}

/// Which threads a thread list reads.
nonisolated package enum ThreadListScope: Sendable, Equatable, Hashable {
    /// One room's threads: a conversation's Threads tab.
    case room(RoomId)
    /// The threads the account took part in, across every room it is in: the Threads page the Home list links to, as
    /// Slack's Threads view.
    case participated
}

/// The thread list's live query.
nonisolated package struct ThreadListDefinition: LiveQueryDefinition {
    /// This device of the account: its user decides authorship, the device the authenticity of decrypted roots.
    package let own: OwnDevice

    /// A definition for `own`'s account.
    package init(own: OwnDevice) {
        self.own = own
    }

    /// The account's own user.
    package var account: UserId {
        own.user
    }

    /// How many pages of stored roots one read looks through at most to fill its page with the threads that show.
    package static let scanPages = 4

    /// Relations (thread summaries), the timeline, decryptions and redactions of roots, member names, and the unread
    /// counts a thread's unread mark is read from.
    private static let rowInputs: Set<InputKind> = [.relations, .timeline, .decryption, .redactions, .summary, .unreadCounts]

    /// The inputs a thread row is made of, account data, which concerns a room's list only when marked at its room (an
    /// ignored-user change, DC 9.9), trust, which decides a decrypted root's authenticity at read time, and the room list,
    /// which says which rooms the account's threads across its rooms come from.
    package var interest: Set<InputKind> {
        Self.rowInputs.union([.accountData, .trust, .roomListOrder])
    }

    /// For a room: changes of a row input inside the room, account data marked at the room, and a trust change wherever it
    /// is marked. For the account's threads across its rooms, any change of those inputs or the room list, wherever it is
    /// marked: the cards span every conversation.
    package func touches(_ changes: DirtySet, parameters: ThreadListParameters) -> Bool {
        switch parameters.scope {
        case .room(let room):
            ChangeMatch.touches(changes, kinds: Self.rowInputs, room: room)
                || !changes.restricted(to: [.accountData], .room(room)).isEmpty
                || ChangeMatch.touches(changes, kinds: [.trust])
        case .participated:
            ChangeMatch.touches(changes, kinds: interest)
        }
    }

    /// The roots most recently active first by the time of their newest shown reply, each with its root event as a quote
    /// reads it, or where the root's fetch stands when the store lacks it (C89), and the conversation it is in.
    ///
    /// Stored roots come in the stored order (the newest reply's time, ignored or not; `ThreadRootsQuery`, or
    /// `ParticipatedThreadRootsQuery` across the account's rooms), a page at a time. A thread's shown newest reply is its
    /// stored one or one placed before it, so its shown time is not later than its stored one, and the read stops once it
    /// holds a page of shown threads and the next stored root's time is not later than the page's last; it looks through
    /// `scanPages` pages at most.
    package func read(_ parameters: ThreadListParameters, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> ThreadListPage {
        var rooms: [RoomId: ThreadRoomRead] = [:]
        if case .room(let room) = parameters.scope {
            guard case .interned(let nid) = try snapshot.lookup(room) else {
                return ThreadListPage(roots: [])
            }
            rooms[room] = try ThreadRoomRead(room, nid: nid, account: account, in: snapshot)
        }
        let limit = try parameters.rows.limit().value
        var shown: [ShownRoot] = []
        var scanned = 0
        scan: for page in 0..<Self.scanPages {
            let offset = Int64(page) &* Int64(limit)
            let rows: [ParticipatedThreadRootRow]
            switch parameters.scope {
            case .room(let room):
                guard let nid = rooms[room]?.nid else {
                    break scan
                }
                rows = try snapshot.query(ThreadRootsQuery.ofRoom, FabricStore.Parameters(nid.value, Int64(limit), offset)).map {
                    ParticipatedThreadRootRow(root: $0, room: room)
                }
            case .participated:
                rows = try snapshot.query(ParticipatedThreadRootsQuery.acrossRooms, FabricStore.Parameters(Int64(limit), offset))
            }
            for stored in rows {
                let row = stored.root
                if shown.count >= limit, let last = Self.newestFirst(shown).dropFirst(limit &- 1).first, row.activityTime <= last.activityTime {
                    break scan
                }
                scanned &+= 1
                guard case .summary(let summary) = try RelationsRead.threadSummary(of: row.root, in: snapshot) else {
                    continue
                }
                let time = summary.latest == row.latest ? row.activityTime : try Self.time(of: summary.latest, in: snapshot) ?? row.activityTime
                shown.append(ShownRoot(id: row.root, nid: row.rootNid, room: stored.room, summary: summary, activityTime: time, scanned: scanned))
            }
            guard rows.count == limit else {
                break
            }
        }
        var roots: [ThreadRoot] = []
        var unreadReplies: [EventId: Int64] = [:]
        for root in Self.newestFirst(shown).prefix(limit) {
            if rooms[root.room] == nil {
                guard case .interned(let nid) = try snapshot.lookup(root.room) else {
                    continue
                }
                rooms[root.room] = try ThreadRoomRead(root.room, nid: nid, account: account, in: snapshot)
            }
            guard var room = rooms[root.room] else {
                continue
            }
            let read = try SourceEventReader(room: root.room, own: own, clear: try ClearArrival.room(root.room, in: snapshot), names: room.names)
                .referenced(root.id, in: snapshot)
            room.names = read.names
            rooms[root.room] = room
            let unread = try ThreadUnreadRead.mark(of: root.nid, inRoom: room.nid.value, snapshot: snapshot)
            roots.append(
                ThreadRoot(
                    id: root.id, room: root.room, root: read.source, summary: root.summary, unread: unread, serverNotices: room.serverNotices,
                    conversation: room.conversation))
            if parameters.cardReplies > 0 {
                unreadReplies[root.id] = try ThreadUnreadRead.count(of: root.nid, inRoom: room.nid.value, snapshot: snapshot)
            }
        }
        var page = ThreadListPage(roots: roots)
        if parameters.cardReplies > 0 {
            page.unreadReplies = unreadReplies
            let timelines = TimelineSnapshot(own: own)
            // The events whose mentions the cards name, by their room, in the order the cards first show each room.
            var mentioning: [(room: RoomId, events: [SourceEvent])] = []
            for root in roots {
                let thread = try timelines.read(parameters.cardTimeline(of: root.id, in: root.room), in: snapshot)
                page.threads[root.id] = thread
                let holdsReplies = thread.rows.contains { if case .event = $0.content { true } else { false } }
                var latest: SourceEvent?
                if !holdsReplies, let event = try timelines.eventRow(root.summary.latest, room: root.room, in: snapshot) {
                    page.latest[root.id] = event
                    latest = event
                }
                var names = rooms[root.room]?.names ?? SenderNames()
                var people: [ThreadReplier] = []
                for user in try ThreadParticipants.of(root: root.id, own: account, in: snapshot) {
                    let name: UserText? =
                        switch try names.name(of: user, in: root.room, snapshot: snapshot) {
                        case .named(let named): named
                        case .notNamed: nil
                        }
                    people.append(ThreadReplier(user: user, name: name))
                }
                rooms[root.room]?.names = names
                page.people[root.id] = people
                var events: [SourceEvent] = []
                if case .stored(let event) = root.root {
                    events.append(event)
                }
                events += latest.map { [$0] } ?? []
                events += MentionedPeople.events(of: thread.rows)
                if let index = mentioning.firstIndex(where: { $0.room == root.room }) {
                    mentioning[index].events += events
                } else {
                    mentioning.append((root.room, events))
                }
            }
            for (room, events) in mentioning {
                var names = rooms[room]?.names ?? SenderNames()
                let (named, unknown) = try MentionedPeople.names(in: events, room: room, names: &names, snapshot: snapshot)
                rooms[room]?.names = names
                page.mentionedNames.merge(named) { first, _ in first }
                if !unknown.isEmpty {
                    page.unknownMentioned[room] = unknown
                }
            }
        }
        return page
    }

    /// `roots` by the time of their newest shown reply, newest first; equal times keep the stored order.
    private static func newestFirst(_ roots: [ShownRoot]) -> [ShownRoot] {
        roots.sorted { ($0.activityTime, -$0.scanned) > ($1.activityTime, -$1.scanned) }
    }

    /// The server time of `event`, when the store holds it: a thread's newest shown reply when an ignored user's reply
    /// came after it.
    private static func time(of event: EventId, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> Int64? {
        guard case .interned(let reference) = try snapshot.lookup(event) else {
            return nil
        }
        return try snapshot.query(EventTimeQuery.ofEvent, reference.nid.value).first
    }

    /// The items and their diff.
    package func build(_ page: ThreadListPage, parameters: ThreadListParameters, prior: Prior<ThreadListOutput>) -> ThreadListOutput {
        let notices = Dictionary(page.roots.map { ($0.id, $0.serverNotices) }) { first, _ in first }
        let items = page.roots.map { root -> ThreadListItem in
            let classifier = EventClassifier(account: account, thread: .main, serverNotices: root.serverNotices, formatter: parameters.formatter)
            return ThreadListItem(
                id: root.id, room: root.room, root: classifier.referenced(root.root), replies: root.summary.replies,
                participation: root.summary.participation, latest: root.summary.latest, unread: root.unread, conversation: root.conversation)
        }
        let diff: ListDiff =
            switch prior {
            case .nothingShown: .inserting(count: items.count)
            case .shown(let shown): ListDiffer.diff(from: shown.items, to: items)
            }
        guard parameters.cardReplies > 0 else {
            return ThreadListOutput(items: items, diff: diff)
        }
        let timelines = TimelineDefinition(own: own)
        let cards = items.map { item -> ThreadsTabCard in
            guard let thread = page.threads[item.id] else {
                return ThreadsTabCard(thread: item, root: nil, replies: [])
            }
            let output = timelines.build(thread, parameters: parameters.cardTimeline(of: item.id, in: item.room), prior: .nothingShown)
            var replies = output.items.filter(ThreadsTabCard.showsInCard)
            var ordered = true
            if replies.isEmpty, let latest = page.latest[item.id] {
                let builder = TimelineBuilder(
                    classifier: EventClassifier(
                        account: account, thread: .thread(root: item.id), serverNotices: notices[item.id] ?? .untagged, formatter: parameters.formatter),
                    formatter: parameters.formatter)
                replies = builder.item(of: latest).map { [$0] } ?? []
                ordered = false
            }
            let people = page.people[item.id] ?? []
            return ThreadsTabCard(
                thread: item, root: output.threadRoot?.withoutThreadMark, replies: replies, people: people.filter { $0.user != account },
                withYou: people.contains { $0.user == account }, ordered: ordered,
                unreadReplies: page.unreadReplies[item.id] ?? 0)
        }
        var output = ThreadListOutput(items: items, diff: diff, cards: cards)
        output.mentionedNames = page.mentionedNames
        output.unknownMentioned = page.unknownMentioned
        return output
    }
}

/// What the thread list shows: a room's threads or the account's across its rooms, and how many threads.
nonisolated package struct ThreadListParameters: Sendable, Equatable {
    /// Which threads.
    package let scope: ThreadListScope
    /// How many threads to read.
    package let rows: PageRows
    /// The formatter of times.
    package let formatter: TimeFormatter
    /// How many of each thread's newest replies the Threads tab's cards show as rows (`ThreadsTabCard`); none reads no
    /// thread's rows, only the list.
    package let cardReplies: Int
    /// The threads whose cards were expanded in place, with the rows each reads instead of `cardReplies`
    /// (`ThreadListModel.showMoreReplies(of:)`).
    package private(set) var expanded: [EventId: Int] = [:]

    /// The first `rows` threads of `room`, their times formatted by `formatter`, each with its `cardReplies` newest
    /// replies as rows when that is above zero.
    package init(room: RoomId, rows: PageRows, formatter: TimeFormatter, cardReplies: Int = 0) {
        self.init(scope: .room(room), rows: rows, formatter: formatter, cardReplies: cardReplies)
    }

    /// The first `rows` threads of `scope`, their times formatted by `formatter`, each with its `cardReplies` newest
    /// replies as rows when that is above zero.
    package init(scope: ThreadListScope, rows: PageRows, formatter: TimeFormatter, cardReplies: Int = 0) {
        self.scope = scope
        self.rows = rows
        self.formatter = formatter
        self.cardReplies = max(cardReplies, 0)
    }

    /// The parameters of `root`'s thread in `room` read at its live end for its card: its newest `cardReplies` stored
    /// rows, and its root beside them (`TimelineOutput.threadRoot`).
    package func cardTimeline(of root: EventId, in room: RoomId) -> TimelineParameters {
        TimelineParameters(room: room, thread: .thread(root: root), anchor: .liveEnd, rows: TimelineRows(clamping: replies(of: root)), formatter: formatter)
    }

    /// The rows `root`'s card reads: its expansion, else `cardReplies`.
    package func replies(of root: EventId) -> Int {
        expanded[root] ?? cardReplies
    }

    /// These parameters with `root`'s card reading `count` rows.
    package func showing(_ count: Int, repliesOf root: EventId) -> ThreadListParameters {
        var changed = self
        changed.expanded[root] = max(count, cardReplies)
        return changed
    }
}

/// One snapshot's threads.
nonisolated package struct ThreadListPage: Sendable {
    /// The roots, most recently active first.
    package let roots: [ThreadRoot]
    /// Each listed thread's newest rows and root, read in the same snapshot, when the parameters ask for cards.
    package var threads: [EventId: TimelinePage] = [:]
    /// Each listed thread's people (`ThreadParticipants`) with their names in the room, read in the same snapshot, when the
    /// parameters ask for cards.
    package var people: [EventId: [ThreadReplier]] = [:]
    /// The newest reply of each listed thread that has no stored order (never opened), read as a row by its ID, so its
    /// card shows it all the same.
    package var latest: [EventId: SourceEvent] = [:]
    /// How many replies of each listed thread the user has not read, when the parameters ask for cards.
    package var unreadReplies: [EventId: Int64] = [:]
    /// The names of the people the cards' messages mention, as the store holds them (`MentionedPeople`), and the people
    /// of whom it holds nothing, whom the model asks the loader for (owner report R14).
    package var mentionedNames: [UserId: UserText] = [:]
    /// The mentioned people of whom the store holds nothing, by the room whose card mentions them.
    package var unknownMentioned: [RoomId: [UserId]] = [:]
}

/// A root whose thread shows, with its summary without ignored users and the place it was read at.
nonisolated private struct ShownRoot {
    /// The root.
    let id: EventId
    /// The root's event integer.
    let nid: Int64
    /// The room it is in.
    let room: RoomId
    /// Its shown summary.
    let summary: ThreadSummary
    /// The server time of its newest shown reply, in milliseconds.
    let activityTime: Int64
    /// Its position in the stored order, from 1.
    let scanned: Int
}

/// One root with its summary.
nonisolated package struct ThreadRoot: Sendable {
    /// The root's ID.
    package let id: EventId
    /// The room it is in.
    package let room: RoomId
    /// What the snapshot holds of the root.
    package let root: ReferencedSource
    /// Its thread summary.
    package let summary: ThreadSummary
    /// Whether the thread has replies the user has not read.
    package let unread: ThreadUnreadMark
    /// Whether its room is the server-notices room, read in the same snapshot as the root (DC 9.9).
    package let serverNotices: ServerNoticeRoom
    /// Its conversation as a card's head names it.
    package let conversation: ThreadConversation
}

/// What a thread list's read knows of a room its threads are in, read once per room and read.
nonisolated private struct ThreadRoomRead {
    /// The room's integer.
    let nid: RoomNid
    /// Whether it is the server-notices room.
    let serverNotices: ServerNoticeRoom
    /// Its members' names read so far.
    var names = SenderNames()
    /// Its name and mark.
    let conversation: ThreadConversation

    /// Reads `room` (interned as `nid`) for `account`.
    init(_ room: RoomId, nid: RoomNid, account: UserId, in snapshot: borrowing ReadTransaction) throws(StoreFailure) {
        self.nid = nid
        serverNotices = try ServerNoticeRoom.of(nid, in: snapshot)
        let (name, mark) = try MentionRowsDefinition.conversation(room, facts: RoomFacts(account: account), in: snapshot)
        conversation = ThreadConversation(name: name, mark: mark)
    }
}

/// The conversation a thread is in, as its card's head names it over the thread's people (Slack's Threads view): its
/// name and its mark, a person for a direct conversation and the room's access glyph otherwise, as a Mentions row
/// shows its conversation.
nonisolated package struct ThreadConversation: Sendable, Equatable {
    /// Its name, when the store has summarised it.
    package let name: RoomDisplayName?
    /// Its mark.
    package let mark: MentionConversationMark

    /// A conversation from its parts.
    package init(name: RoomDisplayName?, mark: MentionConversationMark) {
        self.name = name
        self.mark = mark
    }
}

/// One thread as the list shows it.
nonisolated package struct ThreadListItem: Sendable, Identifiable, Equatable {
    /// The root event.
    package let id: EventId
    /// The room it is in.
    package let room: RoomId
    /// The root as a timeline row would show it, or the placeholder of its fetch.
    package let root: ReferencedEvent
    /// The reply count to show.
    package let replies: ThreadReplyCount
    /// Whether the user took part.
    package let participation: Participation
    /// The newest reply.
    package let latest: EventId
    /// Whether the thread has replies the user has not read.
    package let unread: ThreadUnreadMark
    /// Its conversation as a card's head names it.
    package let conversation: ThreadConversation
}

/// What the thread list's builder produces.
nonisolated package struct ThreadListOutput: Sendable {
    /// The threads.
    package let items: [ThreadListItem]
    /// The change from the threads shown before.
    package let diff: ListDiff
    /// The Threads tab's cards, one per thread in the order of `items`, when the parameters asked for cards.
    package var cards: [ThreadsTabCard] = []
    /// The names of the people the cards' messages mention (`ThreadListPage.mentionedNames`).
    package var mentionedNames: [UserId: UserText] = [:]
    /// The mentioned people of whom the store holds nothing, by the room whose card mentions them.
    package var unknownMentioned: [RoomId: [UserId]] = [:]
}

/// The thread roots of a room, most recently active first by the server time of the stored newest reply (the root's when
/// the store lacks that reply), then by the commit that stored it, stored or not, without the roots an ignored user sent
/// (DC 9.9): a root the store lacks is kept until it is fetched (C89). One page at an offset.
///
/// Time, not commit, is the order: the server's thread list arrives newest first a page at a time, so each older page is
/// committed later than the newer one before it and a commit order put last year's threads at the top. A live reply carries
/// the server's present time, so its thread still moves to the top.
nonisolated enum ThreadRootsQuery: StoreQuery {
    /// One room's roots.
    case ofRoom

    /// The room integer, the limit and the offset.
    typealias Bindings = Parameters<Int64, Int64, Int64>
    /// One root.
    typealias Row = ThreadRootRow

    /// The SQL; the sender probe seeks the primary key of `ignored_user`.
    var sql: StaticString {
        """
        SELECT er.event_id, s.activity_commit, s.root_nid, COALESCE(l.origin_ts, e.origin_ts, 0) AS activity_ts, le.event_id
        FROM thread_summary AS s
        JOIN event_ref AS er ON er.event_nid = s.root_nid
        JOIN event_ref AS le ON le.event_nid = s.latest_nid
        LEFT JOIN event AS e ON e.event_nid = s.root_nid
        LEFT JOIN event AS l ON l.event_nid = s.latest_nid
        WHERE s.room_nid = ?1
          AND (e.event_nid IS NULL OR NOT EXISTS (SELECT 1 FROM ignored_user AS iu WHERE iu.user_nid = e.sender_nid))
        ORDER BY activity_ts DESC, s.activity_commit DESC, s.root_nid DESC
        LIMIT ?2 OFFSET ?3
        """
    }

    /// `sync`.
    var module: SchemaModuleID { .sync }
    /// Runs at every thread-list update.
    var heat: StatementHeat { .hot }
}

/// One root of the thread list's read.
nonisolated struct ThreadRootRow: SQLRowDecodable, Sendable {
    /// The root event.
    let root: EventId
    /// The commit that stored its newest reply, ignored or not.
    let activityCommit: Int64
    /// The root's event integer.
    let rootNid: Int64
    /// The server time of its newest reply, ignored or not (the root's when the store lacks the reply), in milliseconds.
    let activityTime: Int64
    /// Its newest reply, ignored or not.
    let latest: EventId

    /// Decodes `event_id, activity_commit, root_nid, activity_ts, latest event_id`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        guard let root = try? EventId(try row.text(0)) else {
            throw row.failure(0, .outOfRange)
        }
        self.root = root
        activityCommit = try row.int64(1)
        rootNid = try row.int64(2)
        activityTime = try row.int64(3)
        guard let latest = try? EventId(try row.text(4)) else {
            throw row.failure(4, .outOfRange)
        }
        self.latest = latest
    }
}

/// The thread roots the account took part in (it sent the root or a reply, `thread_summary.participated`), in every room
/// it is in (the room list's rooms, not its invitations), in `ThreadRootsQuery`'s order and without the roots an ignored
/// user sent, each with its room: the threads Slack's Threads view lists. One page at an offset.
nonisolated enum ParticipatedThreadRootsQuery: StoreQuery {
    /// The account's roots across its rooms.
    case acrossRooms

    /// The limit and the offset.
    typealias Bindings = Parameters<Int64, Int64>
    /// One root and its room.
    typealias Row = ParticipatedThreadRootRow

    /// The SQL; the room list and the references seek their primary keys, as the events and the sender probe do.
    var sql: StaticString {
        """
        SELECT er.event_id, s.activity_commit, s.root_nid, COALESCE(l.origin_ts, e.origin_ts, 0) AS activity_ts, le.event_id, rr.room_id
        FROM thread_summary AS s
        JOIN room_list_entry AS rl ON rl.room_nid = s.room_nid
        JOIN room_ref AS rr ON rr.room_nid = s.room_nid
        JOIN event_ref AS er ON er.event_nid = s.root_nid
        JOIN event_ref AS le ON le.event_nid = s.latest_nid
        LEFT JOIN event AS e ON e.event_nid = s.root_nid
        LEFT JOIN event AS l ON l.event_nid = s.latest_nid
        WHERE s.participated = 2 AND rl.section <> 1
          AND (e.event_nid IS NULL OR NOT EXISTS (SELECT 1 FROM ignored_user AS iu WHERE iu.user_nid = e.sender_nid))
        ORDER BY activity_ts DESC, s.activity_commit DESC, s.root_nid DESC
        LIMIT ?1 OFFSET ?2
        """
    }

    /// `sync`.
    var module: SchemaModuleID { .sync }
    /// Runs at every update of the account's threads.
    var heat: StatementHeat { .hot }
}

/// One root of a thread list's read with the room it is in.
nonisolated struct ParticipatedThreadRootRow: SQLRowDecodable, Sendable {
    /// The root as a room's read has it.
    let root: ThreadRootRow
    /// Its room.
    let room: RoomId

    /// A room's root in `room`.
    init(root: ThreadRootRow, room: RoomId) {
        self.root = root
        self.room = room
    }

    /// Decodes `ThreadRootRow`'s columns and `room_id`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        root = try ThreadRootRow(row: row)
        guard let room = try? RoomId(try row.text(5)) else {
            throw row.failure(5, .outOfRange)
        }
        self.room = room
    }
}

/// The server time of one stored event (hot: per listed thread whose newest reply an ignored user sent).
nonisolated enum EventTimeQuery: StoreQuery {
    /// One event's time.
    case ofEvent

    /// The event integer.
    typealias Bindings = Int64
    /// `origin_ts`.
    typealias Row = Int64

    /// The SQL; seeks the primary key of `event`.
    var sql: StaticString {
        "SELECT origin_ts FROM event WHERE event_nid = ?1"
    }

    /// `sync`.
    var module: SchemaModuleID { .sync }
    /// Runs at a thread-list update.
    var heat: StatementHeat { .hot }
}

/// How a thread list's fetch of the server's threads stands.
package enum ThreadFetch: Sendable, Equatable {
    /// Requests are being made (or the fetch was cancelled with the model before it ended).
    case fetching
    /// It ended after `pages` stored pages: a page of rows was fetched, or the server had no further page.
    case complete(pages: Int)
    /// A request ended without a page (another process owns the account, or it failed); the store's threads stay
    /// shown.
    case stopped(ThreadHistoryResult)
}

/// What the thread list shows.
package enum ThreadListContent {
    /// The first read has not finished.
    case loading
    /// The threads.
    case loaded(ThreadListOutput)
    /// The last read failed; the threads before stay shown.
    case failedKeeping(ThreadListOutput, StoreFailure)
    /// The first read failed.
    case failed(StoreFailure)

    /// Whether the failed local read can be repeated under the store's failure policy.
    package var canRetryRead: Bool {
        let failure: StoreFailure
        switch self {
        case .failed(let error), .failedKeeping(_, let error): failure = error
        case .loading, .loaded: return false
        }
        return failure.failureClass(under: .salvageReadOnly) == .storageTransient
    }

    /// The Threads tab's cards shown now; none while nothing is shown.
    package var cards: [ThreadsTabCard] {
        switch self {
        case .loaded(let output), .failedKeeping(let output, _): output.cards
        case .loading, .failed: []
        }
    }
}
