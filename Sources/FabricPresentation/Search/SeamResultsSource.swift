package import FabricCore
package import FabricE2EE
package import FabricSearch
package import FabricStore
package import Foundation
internal import FabricProtocol
internal import FabricSync
internal import Synchronization

/// The results page's source in the app (`docs/research/search-spec-proposal.md#the-search-engine-contract`): the account's message search through the
/// seam (`AccountMessageSearch`), whichever engine answers it, and the account's directories for the rest.
///
/// - Messages are the seam's pages, from the engine that answered the query's first page. Files are the same pages with
///   `has:file` added where the engine answering takes filters, and otherwise the hits whose kinds say file or image.
/// - People and conversation filters are resolved by the directory resolver before any engine is asked: a filter that
///   names no one, or several, gives a page of no items that says so (S7), whatever the engine.
/// - The sorts are those the engine answering the account honours (`abilities`): Newest always, Most Relevant and Oldest
///   only from an engine that ranks and reads back, so the menu never offers an order the answer would not be in.
/// - Counts come from the seam (none from an engine that cannot count) and from the directories.
/// - Corrections are the seam's.
/// - Each first page carries its coverage as the answering engine states it (`SearchResultsPage.coverage`), so the
///   coverage note is true for the engine that answered.
///
/// A cursor is the seam's own, written with the kind, the order and the text it was made for, so a cursor of another
/// request is expired, never continued.
///
/// ```swift
/// let source = SeamResultsSource(search: surface.messageSearch, resolver: resolver, directory: directory, readers: readers,
///     own: own.user, locale: locale, title: title, dates: dates)
/// ```
nonisolated package struct SeamResultsSource: SearchResultsSource {
    /// The most conversations or people one page lists, and the most a count counts.
    static let directoryLimit = 24
    /// The most filter values a popover offers.
    static let valueLimit = 8

    /// The account's message search.
    let search: any AccountMessageSearch
    /// The account's eligible older-history search, absent when this account cannot use it.
    let server: ServerSearchSession?
    /// The view's pages of messages, of files and of counts, each with its own sequence, so a page of one kind never
    /// supersedes a page of another.
    let messagePages: any MessageSearchPaging
    /// The files kind's pages.
    let filePages: any MessageSearchPaging
    /// The counts' pages.
    let countPages: any MessageSearchPaging
    /// The people and conversations of the account, for filters and popovers.
    let resolver: DirectoryValueResolver
    /// The room and people directories, for the conversations and people kinds.
    let directory: DirectorySearch
    /// The account's store, for a hit's names and a conversation's facts.
    let readers: ReaderPool
    /// The account's device, whose trust the event reader needs.
    let device: OwnDevice
    /// The account's user.
    var own: UserId { device.user }
    /// The locale names are written in.
    let locale: Locale
    /// A room's title as the list writes it.
    let title: @Sendable (RoomTitle) -> String
    /// Today and the time zone dates in the query are read in.
    let dates: @Sendable () -> QueryDateContext
    /// The sequences given to requests.
    private let sequence: SeamSequence

    /// A source over the account's `search`, its directories and its store.
    package init(
        search: any AccountMessageSearch, resolver: DirectoryValueResolver, directory: DirectorySearch, readers: ReaderPool, own: OwnDevice,
        locale: Locale, title: @escaping @Sendable (RoomTitle) -> String, dates: @escaping @Sendable () -> QueryDateContext,
        server: ServerSearchSession? = nil
    ) {
        self.search = search
        self.server = server
        messagePages = search.pager()
        filePages = search.pager()
        countPages = search.pager()
        self.resolver = resolver
        self.directory = directory
        self.readers = readers
        device = own
        self.locale = locale
        self.title = title
        self.dates = dates
        sequence = SeamSequence()
    }

    /// The orders the engine answering the account honours, in the menu's order.
    package func sorts() async -> [SearchPageSort] {
        let abilities = await search.abilities(.account, visible: .everything)
        return SearchPageSort.allCases.filter { sort in
            switch sort {
            case .relevance: abilities.contains(.relevance)
            case .newest: true
            case .oldest: abilities.contains(.oldest)
            }
        }
    }

    /// The toggles and popovers the engine answering the account honours: each only where the seam's abilities name its
    /// filter. Both engines search within a conversation scope.
    package func filters() async -> SearchHonouredFilters {
        let abilities = await search.abilities(.account, visible: .everything)
        let toggles = SearchQuickToggle.allCases.filter { toggle in
            switch toggle {
            case .mentionsMe: abilities.contains(.mentions)
            case .hasLink: abilities.contains(.hasLink)
            case .inThread: abilities.contains(.isThread)
            case .lastSevenDays: abilities.contains(.dates)
            }
        }
        var facets: Set<SearchFilterFacet> = [.conversations]
        if abilities.contains(.from) {
            facets.insert(.people)
        }
        return SearchHonouredFilters(toggles: Set(toggles), facets: facets)
    }

    /// One page of `request`.
    package func page(_ request: SearchPageRequest) async throws(SearchPageFailure) -> SearchResultsPage {
        switch request.kind {
        case .messages, .files:
            return try await messagePage(request)
        case .conversations:
            return SearchResultsPage(items: await conversations(matching: request.text).map(SearchResultItem.conversation))
        case .people:
            return SearchResultsPage(items: await people(matching: request.text).map(SearchResultItem.person))
        }
    }

    /// How many results each kind holds: messages and files from an engine that counts, conversations and people up to
    /// the directory's limit.
    package func counts(_ request: SearchPageRequest) async throws(SearchPageFailure) -> [SearchResultKind: SearchCount] {
        var counts: [SearchResultKind: SearchCount] = [:]
        for kind in [SearchResultKind.messages, .files] {
            guard case .ready(let ready) = await prepared(request.listing(kind)) else {
                if kind == .messages {
                    counts[.messages] = .exact(0)
                }
                continue
            }
            let counted: MessagePageCounts?
            do throws(SearchFailure) {
                counted = try await countPages.counts(ready.request)
            } catch {
                counted = nil
            }
            if let counted {
                counts[kind] = counted.exact ? .exact(counted.total) : .atLeast(counted.total)
            }
        }
        counts[.conversations] = Self.count(await conversations(matching: request.text).count)
        counts[.people] = Self.count(await people(matching: request.text).count)
        return counts
    }

    /// The seam's corrections of `term`, best first.
    package func corrections(of term: String) async -> [String] {
        do throws(SearchFailure) {
            return try await search.corrections(of: UserText(term), visible: .everything).map { $0.word.revealForDisplay() }
        } catch {
            return []
        }
    }

    /// The people or conversations a popover offers for `typed`, from the directories.
    package func values(of facet: SearchFilterFacet, typed: String, for request: SearchPageRequest) async throws(SearchPageFailure) -> [SearchFacetValue] {
        let text = typed.trimmingCharacters(in: .whitespaces)
        do throws(StoreFailure) {
            switch facet {
            case .people:
                let people = try await resolver.people(beginning: text, limit: Self.valueLimit)
                return people.map { SearchFacetValue(value: $0.userID.rawValue, name: $0.displayName, mark: .person($0.userID), recent: false) }
            case .conversations:
                let found = try await resolver.conversations(beginning: text, limit: Self.valueLimit)
                let facts = try await readConversations(of: found.map(\.roomID))
                return facts.map {
                    SearchFacetValue(value: $0.room.rawValue, name: $0.name, mark: .room($0.mark), recent: false, address: $0.addresses.first)
                }
            }
        } catch {
            throw .unavailable
        }
    }

    /// Fetches an explicitly requested page through the existing server search and its indexed islands.
    package func olderMessages(_ query: SearchQuery, using previous: ServerSearchPager?) async -> SearchOlderPage {
        guard let server else { return .finished }
        do {
            let pager: ServerSearchPager
            if let previous {
                let scope = query.scope
                if case .rooms(let sent) = scope {
                    let current = try await readers.read { snapshot throws(StoreFailure) in
                        try ServerSearchRooms.eligible(in: scope, snapshot: snapshot)
                    }.value
                    guard Set(current) == sent.rooms else { return .finished }
                }
                pager = previous
                await pager.retry()
            } else {
                pager = try await server.pager(for: query)
            }
            switch await pager.next() {
            case .end, .stoppedAfterFailure: return .finished
            case .failed(let failure): return .failed(failure, retry: pager)
            case .page(let page, let remainder):
                let hits = try await server.hits(of: page).map { hit in
                    let marks: MessageHitMarks = switch hit.emphasis {
                    case .queryTerms: .queryTerms
                    case .serverHighlights(let words): .serverHighlights(words)
                    }
                    return MessagePageHit(
                        event: hit.event, room: hit.room, sender: nil, threadRoot: nil, kinds: [], text: hit.text,
                        key: hit.key, score: nil, marks: marks, standing: .current)
                }
                let items = await described(hits, kind: .messages, keepsFiles: false, query: query.text.revealForDisplay(), found: .serverOnly)
                return .results(items, more: remainder == .morePages ? pager : nil)
            }
        } catch {
            return .failed(.failed(.storageTransient), retry: nil)
        }
    }

    // MARK: - Messages and files

    /// A request ready for the seam, or the page that answers it without an engine.
    enum Prepared {
        /// The seam's request.
        case ready(Ready)
        /// No engine is asked: a filter names no one or several (S7).
        case answered(SearchResultsPage)
    }

    /// The seam's request of a page request, and what it was made of.
    struct Ready {
        /// The request.
        let request: MessagePageRequest
        /// Whether the files kind keeps only the hits that are files, because the engine answering cannot take `has:file`.
        let keepsFiles: Bool
    }

    /// `request` read, resolved and made the seam's request.
    func prepared(_ request: SearchPageRequest) async -> Prepared {
        let files = request.kind == .files
        let filters = await search.abilities(.account, visible: .everything).contains(.hasFile)
        let typed = files && filters ? request.text + " has:file" : request.text
        let parsed = SearchQueryParser.parse(typed, dates: dates())
        let resolved = await parsed.resolved(by: resolver)
        let unresolved = Self.unresolved(resolved, text: typed)
        guard unresolved.isEmpty, let structured = resolved.structured else {
            return .answered(SearchResultsPage(items: [], unresolved: unresolved))
        }
        let rooms = Self.requiredRooms(in: structured)
        let scope: SearchScope
        if let rooms {
            guard let scoped = try? SearchRooms(rooms) else {
                return .answered(SearchResultsPage(items: []))
            }
            scope = .rooms(scoped)
        } else {
            scope = .account
        }
        let words = NSMutableString(string: typed)
        for group in parsed.groups.reversed() where group.clauses.allSatisfy(Self.isPositiveConversation) {
            words.deleteCharacters(in: NSRange(location: group.span.start, length: group.span.length))
        }
        let seam = MessagePageRequest(
            typed: UserText(words as String), query: structured, sort: Self.sort(request.sort), scope: scope, visible: .everything, after: nil,
            pageSize: request.pageSize, sequence: sequence.next())
        return .ready(Ready(request: seam, keepsFiles: files && !filters))
    }

    /// Each all-conversation requirement limits the rooms, including those whose coverage the engine reports.
    private static func requiredRooms(in query: StructuredQuery) -> Set<RoomId>? {
        var rooms: Set<RoomId>?
        for requirement in query.requirements {
            var alternatives = Set<RoomId>()
            for condition in requirement.anyOf {
                guard !condition.excluded, case .conversation(let ids) = condition.test else {
                    alternatives = []
                    break
                }
                alternatives.formUnion(ids)
            }
            if !alternatives.isEmpty {
                rooms = rooms?.intersection(alternatives) ?? alternatives
            }
        }
        return rooms
    }

    /// These clauses are already applied as an engine scope, so they are never message words in the earlier index.
    private static func isPositiveConversation(_ clause: SearchClause) -> Bool {
        if case .filter(.inConversation) = clause.body { return !clause.excluded }
        return false
    }

    /// A page of messages or files.
    func messagePage(_ request: SearchPageRequest) async throws(SearchPageFailure) -> SearchResultsPage {
        let ready: Ready
        switch await prepared(request) {
        case .answered(let page): return page
        case .ready(let made): ready = made
        }
        var seam = ready.request
        if let cursor = request.cursor {
            guard let after = SeamPageCursor.decode(cursor, for: request) else {
                throw .cursorExpired
            }
            seam = seam.continuing(after: after)
        }
        let pages = request.kind == .files ? filePages : messagePages
        let outcome: MessagePageOutcome
        do throws(SearchFailure) {
            outcome = try await pages.page(seam)
        } catch {
            switch error {
            case .cursorExpired: throw .cursorExpired
            case .unsupported: return SearchResultsPage(items: [])
            default: throw .unavailable
            }
        }
        guard case .page(let answer) = outcome else {
            // A newer request of this kind took its place: the page shows that one.
            return SearchResultsPage(items: [])
        }
        let described = await described(answer.hits, kind: request.kind, keepsFiles: ready.keepsFiles, query: seam.typed.revealForDisplay())
        let facts = request.cursor == nil ? await facts(of: answer.coverage) : nil
        let older = request.kind == .messages && request.cursor == nil ? await olderQuery(for: seam) : nil
        let next = answer.next.map { SeamPageCursor.encode($0, for: request) }
        let olderMentions = Set(answer.hits.lazy.filter(\.olderMention).map(\.event))
        let showsOlder = described.contains { item in
            switch item {
            case .message(let message): olderMentions.contains(message.record.event)
            case .file(let file): olderMentions.contains(file.event)
            case .conversation, .person: false
            }
        }
        return SearchResultsPage(
            items: described, ranked: Self.bound(answer.ranked), next: next, coverage: facts, olderMention: showsOlder, olderQuery: older)
    }

    /// The homeserver can take ordinary positive words and a room filter. Other clauses stay local.
    private func olderQuery(for request: MessagePageRequest) async -> SearchQuery? {
        guard server != nil else { return nil }
        var words: [String] = []
        for requirement in request.query.requirements {
            if requirement.anyOf.allSatisfy({ condition in
                if !condition.excluded, case .conversation = condition.test { return true }
                return false
            }) { continue }
            guard requirement.anyOf.count == 1, let condition = requirement.anyOf.first, !condition.excluded,
                case .term(let word, beginning: false) = condition.test else { return nil }
            words.append(word)
        }
        guard !words.isEmpty else { return nil }
        let scope = request.scope
        let rooms = try? await readers.read { snapshot throws(StoreFailure) in try ServerSearchRooms.eligible(in: scope, snapshot: snapshot) }.value
        guard let rooms, let eligible = try? SearchRooms(Set(rooms)) else { return nil }
        return SearchQuery(text: UserText(words.joined(separator: " ")), scope: .rooms(eligible), sequence: request.sequence)
    }

    /// The items of `hits` as `kind` lists them, read in one snapshot; an unreadable store lists the hits by their
    /// records alone.
    func described(_ hits: [MessagePageHit], kind: SearchResultKind, keepsFiles: Bool, query: String, found: SearchFoundWhere = .thisMac) async -> [SearchResultItem] {
        let reader = RoomReader(account: own, locale: locale, title: title)
        let device = device
        let classifier = EventClassifier(
            account: device.user, thread: .main, serverNotices: .untagged, formatter: TimeFormatter(calendar: .autoupdatingCurrent, locale: locale))
        let kept = hits
        do {
            return try await readers.read { snapshot throws(StoreFailure) -> [SearchResultItem] in
                var rooms: [RoomId: SearchConversation] = [:]
                var items: [SearchResultItem] = []
                for hit in kept {
                    let room: SearchConversation
                    if let known = rooms[hit.room] {
                        room = known
                    } else {
                        room = try reader.conversation(hit.room, in: snapshot)
                        rooms[hit.room] = room
                    }
                    // Today's engine knows a hit's event and words only: its sender, name and thread are the store's.
                    let read = try SourceEventReader(
                        room: hit.room, own: device, clear: try ClearArrival.room(hit.room, in: snapshot), names: SenderNames()
                    ).referenced(hit.event, in: snapshot)
                    if case .stored(let event) = read.source {
                        let name: String =
                            switch event.senderName {
                            case .named(let text): text.revealForDisplay()
                            case .notNamed: event.sender.rawValue
                            }
                        var root = hit.threadRoot
                        if case .thread(let thread) = event.assignment {
                            root = thread
                        }
                        if keepsFiles {
                            // The engine cannot take `has:file` and knows no kinds: a file is what the store's message is.
                            guard case .shown(.media(let media)) = classifier.referenced(.stored(event)) else {
                                continue
                            }
                            let visual = media.kind == .image || media.kind == .video
                            let file = SearchAttachment(name: media.media.fileName(body: media.body.revealForDisplay()).value, kind: visual ? .visual : .document)
                            items.append(
                                .file(
                                    SearchFileHit(
                                        event: hit.event, room: hit.room, file: file, sender: SearchSender(user: event.sender, name: name),
                                        roomName: room.name, sent: TimeFormatter.date(of: event.timestamp), matches: [])))
                            continue
                        }
                        let bodyStyle: MessageStyle = classifier.showsNotice(event) ? .notice : .text
                        items.append(Self.item(
                            of: hit, kind: kind, query: query, sender: event.sender, name: name, room: room, threadRoot: root, authenticity: event.authenticity,
                            bodyStyle: bodyStyle, found: found))
                    } else if !keepsFiles, let sender = hit.sender {
                        let name = try Self.name(of: sender, in: hit.room, snapshot: snapshot)
                        items.append(Self.item(of: hit, kind: kind, query: query, sender: sender, name: name, room: room, threadRoot: hit.threadRoot, found: found))
                    }
                }
                return items
            }.value
        } catch {
            guard !keepsFiles else {
                return []
            }
            return kept.compactMap { hit in
                hit.sender.map { sender in
                    Self.item(of: hit, kind: kind, query: query, sender: sender, name: sender.rawValue, room: Self.unknownRoom(hit.room), threadRoot: hit.threadRoot,
                              found: found)
                }
            }
        }
    }

    /// One hit of `sender`, named `name` in its conversation and in the thread of `threadRoot`, as `kind` lists it.
    static func item(
        of hit: MessagePageHit, kind: SearchResultKind, query: String, sender user: UserId, name: String, room: SearchConversation, threadRoot: EventId?,
        authenticity: AuthenticityMark? = nil, bodyStyle: MessageStyle = .text, found: SearchFoundWhere = .thisMac
    ) -> SearchResultItem {
        let sender = SearchSender(user: user, name: name)
        let record = SearchPageRecord(
            event: hit.event, room: hit.room, sender: user, threadRoot: threadRoot,
            kinds: hit.kinds, text: hit.text.revealForDisplay(), sent: Date(timeIntervalSince1970: Double(hit.key.milliseconds) / 1_000))
        let matches = spans(marks: hit.marks, in: record.text, query: query)
        switch kind {
        case .files:
            let file = SearchAttachment(name: record.text, kind: hit.kinds.contains(.image) ? .visual : .document)
            return .file(SearchFileHit(event: hit.event, room: hit.room, file: file, sender: sender, roomName: room.name, sent: record.sent, matches: matches))
        case .messages, .conversations, .people:
            let context = Self.context(of: room, inThread: threadRoot != nil)
            let standing = SearchHitStanding(
                conversation: hit.standing.conversation == .left ? .left : .joined, event: hit.standing.event == .evicted ? .evicted : .held)
            return .message(
                SearchMessageResult(
                    record: record, score: hit.score ?? 0, matches: matches, senderName: sender.name, context: context,
                    found: found, standing: standing, authenticity: authenticity, bodyStyle: bodyStyle))
        }
    }

    /// The context line of a hit in `room`: the thread's room for a reply, the person of a direct conversation, else the
    /// room, as today's cards write it (`StoreSearchDescriber.context`).
    static func context(of room: SearchConversation, inThread: Bool) -> SearchCardContext {
        if inThread {
            return .thread(roomName: room.name, mark: room.mark)
        }
        if case .person = room.mark {
            return .direct(person: room.name)
        }
        return .room(name: room.name, mark: room.mark)
    }

    /// Keeps the engine's graded spans or finds the earlier index's folded terms in the displayed text.
    static func spans(marks: MessageHitMarks, in text: String, query: String) -> [SearchMatchSpan] {
        let words: String
        switch marks {
        case .spans(let spans):
            return spans.compactMap { span in
                SearchMatchGrade(rawValue: span.grade.rawValue).map { SearchMatchSpan(span.range, grade: $0) }
            }
        case .queryTerms:
            words = query
        case .serverHighlights(let highlights):
            words = highlights.map { $0.revealForDisplay() }.joined(separator: " ")
        }
        return SearchMarks.ranges(in: text, query: words, rule: .message).map { range in
            let span = NSRange(range, in: text)
            return SearchMatchSpan(span.location..<NSMaxRange(span), grade: .folded)
        }
    }

    /// The name `user` has in `room`, or the user ID.
    static func name(of user: UserId, in room: RoomId, snapshot: borrowing ReadTransaction) throws(StoreFailure) -> String {
        switch try RoomSummaryRead.memberName(of: user, in: room, snapshot: snapshot) {
        case .named(let text): text.revealForDisplay()
        case .notNamed: user.rawValue
        }
    }

    /// A conversation the store could not describe: its ID and a private room's mark.
    static func unknownRoom(_ room: RoomId) -> SearchConversation {
        SearchConversation(room: room, name: room.rawValue, mark: .privateRoom, line: .members(0), membership: .other, encrypted: nil, photo: nil)
    }

    // MARK: - Coverage

    /// The coverage note's facts of an answer's coverage, every incomplete conversation named from the store: Show
    /// Conversations lists them all, never a sample (C4).
    func facts(of report: SearchCoverageReport) async -> SearchCoverageFacts {
        var facts = SearchCoverageFacts()
        if let preparing = report.preparing, preparing.total > 0, preparing.searchable < preparing.total {
            facts.indexingPercent = preparing.searchable * 100 / preparing.total
        }
        let waiting = report.incomplete.filter { $0.waitingForKeys + $0.queued > 0 }
        if !waiting.isEmpty {
            facts.waitingForKeys = SearchUnreadMessages(messages: waiting.reduce(0) { $0 + $1.waitingForKeys + $1.queued }, conversations: waiting.count)
        }
        let unreadable = report.incomplete.filter { $0.unreadable > 0 }
        if !unreadable.isEmpty {
            facts.neverReadable = SearchUnreadMessages(messages: unreadable.reduce(0) { $0 + $1.unreadable }, conversations: unreadable.count)
        }
        let short = report.incomplete.compactMap { conversation -> Date? in
            switch conversation.searchedBack {
            case .back(let instant)?, .notDownloaded(let instant)?: TimeFormatter.date(of: instant)
            case .all?, .nothing?, nil: nil
            }
        }
        if let oldest = short.max() {
            facts.downloading = SearchShortHistory(oldest: oldest, conversations: short.count)
        }
        let limited = Self.limits(of: report)
        let named = await conversations(of: limited.map(\.0))
        let names = Dictionary(named.map { ($0.room, $0.name) }, uniquingKeysWith: { first, _ in first })
        facts.incomplete = limited.map { room, limit in SearchIncompleteConversation(room: room, name: names[room] ?? room.rawValue, limit: limit) }
        return facts
    }

    /// Every conversation of `report` whose search is short, with what keeps it short, in the report's order.
    package static func limits(of report: SearchCoverageReport) -> [(room: RoomId, limit: SearchCoverageLimit)] {
        report.incomplete.compactMap { conversation in
            Self.limit(of: conversation).map { (conversation.room, $0) }
        }
    }

    /// What keeps one conversation's search short, if anything the note can say.
    static func limit(of conversation: SearchConversationCoverage) -> SearchCoverageLimit? {
        switch conversation.searchedBack {
        case .back(let instant)?: return .searchedBack(to: TimeFormatter.date(of: instant))
        case .notDownloaded?, .nothing?: return .notDownloaded
        case .all?, nil: break
        }
        // Messages waiting for their keys name the nearer limit: they appear once the keys arrive, so a conversation that
        // also has history to fetch reads as waiting until none is left (the owner's report 12 of 2026-11-22).
        let waiting = conversation.waitingForKeys + conversation.queued
        if waiting > 0 { return .waitingForKeys(messages: waiting) }
        return conversation.history == .gapsRemain ? .notDownloaded : nil
    }

    // MARK: - Conversations and people

    /// The conversations whose shown name matches `text`, best first; none for a query with a filter.
    func conversations(matching text: String) async -> [SearchConversationHit] {
        guard let words = Self.plainWords(of: text) else {
            return []
        }
        let rooms: [RoomId]
        do throws(StoreFailure) {
            rooms = try await directory.rooms(matching: UserText(words.joined(separator: " ")), limit: Self.directoryLimit)
        } catch {
            return []
        }
        return await conversations(of: rooms).filter { $0.membership != .other }.map {
            SearchConversationHit(conversation: $0, matches: Self.beginnings(of: words, in: $0.name))
        }
    }

    /// The people whose name or user ID matches `text`, best first; none for a query with a filter.
    func people(matching text: String) async -> [SearchPersonHit] {
        guard let words = Self.plainWords(of: text) else {
            return []
        }
        let found: [LocalPerson]
        do throws(StoreFailure) {
            found = try await directory.people(matching: UserText(words.joined(separator: " ")), limit: Self.directoryLimit)
        } catch {
            return []
        }
        var hits: [SearchPersonHit] = []
        for person in found where person.user != own {
            let name = person.displayNames.first?.revealForDisplay() ?? Self.localPart(of: person.user)
            let direct: Bool
            if case .conversations(let rooms) = await resolver.resolve(conversation: .direct(.userID(person.user.rawValue))) {
                direct = !rooms.isEmpty
            } else {
                direct = false
            }
            hits.append(SearchPersonHit(user: person.user, name: name, direct: direct, matches: Self.beginnings(of: words, in: name)))
        }
        return hits
    }

    /// The facts of `rooms`, in order; none when the store cannot be read.
    func conversations(of rooms: [RoomId]) async -> [SearchConversation] {
        (try? await readConversations(of: rooms)) ?? []
    }

    /// Reads the actual directory answer, preserving failure for a visible filter lookup.
    private func readConversations(of rooms: [RoomId]) async throws(StoreFailure) -> [SearchConversation] {
        guard !rooms.isEmpty else { return [] }
        let reader = RoomReader(account: own, locale: locale, title: title)
        return try await readers.read { snapshot throws(StoreFailure) -> [SearchConversation] in
            var listed: [SearchConversation] = []
            for room in rooms {
                listed.append(try reader.conversation(room, in: snapshot))
            }
            return listed
        }.value
    }

    /// The local part of `user`'s ID, without the `@`: what names someone with no display name.
    static func localPart(of user: UserId) -> String {
        String(user.rawValue.dropFirst().prefix { $0 != ":" })
    }

    /// The words of `text` when it has no filter clause, nil otherwise (a filter lists messages, not names).
    static func plainWords(of text: String) -> [String]? {
        var words: [String] = []
        for clause in SearchFilterText(text).clauses {
            switch clause.kind {
            case .words(let raw):
                guard !clause.excluded, raw != "OR" else {
                    continue
                }
                words.append(raw.replacingOccurrences(of: "\"", with: "").replacingOccurrences(of: "*", with: ""))
            case .filter:
                return nil
            }
        }
        let kept = words.filter { !$0.isEmpty }
        return kept.isEmpty ? nil : kept
    }

    /// The spans of `name`'s words that begin with one of `words`, folded for case and accents.
    static func beginnings(of words: [String], in name: String) -> [SearchMatchSpan] {
        let wanted = words.map { $0.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil) }
        return StandInWords.words(in: name).compactMap { word in
            wanted.contains { word.folded.hasPrefix($0) } ? SearchMatchSpan(word.range, grade: word.folded == word.lowered ? .accented : .folded) : nil
        }
    }

    // MARK: - Values

    /// The seam's order of a page's sort.
    static func sort(_ sort: SearchPageSort) -> SearchSort {
        switch sort {
        case .relevance: .relevance
        case .newest: .newest
        case .oldest: .oldest
        }
    }

    /// The page's form of a ranking bound.
    static func bound(_ bound: RankingBound) -> SearchRankingBound {
        switch bound {
        case .everyMatch: .everyMatch
        case .newest(let count): .newest(count)
        }
    }

    /// A count up to the directory's limit, which stops counting there.
    static func count(_ count: Int) -> SearchCount {
        count >= directoryLimit ? .atLeast(directoryLimit) : .exact(count)
    }

    /// The filters of `resolved` that name no one or several, as the page shows them (S7), in text order.
    static func unresolved(_ resolved: ResolvedSearchQuery, text: String) -> [SearchUnresolvedFilter] {
        let clauses = Dictionary(resolved.query.indexedClauses.map { ($0.index, $0.clause) }, uniquingKeysWith: { first, _ in first })
        let units = text as NSString
        return resolved.unresolved.compactMap { index in
            guard let clause = clauses[index], case .filter(let filter) = clause.body else {
                return nil
            }
            let span = clause.span
            let written = span.end <= units.length ? units.substring(with: NSRange(location: span.start, length: span.length)) : ""
            let value = written.split(separator: ":", maxSplits: 1).dropFirst().first.map(String.init) ?? written
            let candidates: [SearchFacetValue]
            switch (resolved.people[index], resolved.conversations[index]) {
            case (.ambiguous(let people)?, _):
                candidates = people.map { SearchFacetValue(value: $0.userID.rawValue, name: $0.displayName, mark: .person($0.userID), recent: false) }
            case (_, .ambiguous(let rooms)?):
                candidates = rooms.map { SearchFacetValue(value: $0.roomID.rawValue, name: $0.name, mark: .room(.privateRoom), recent: false) }
            default:
                candidates = []
            }
            return SearchUnresolvedFilter(modifier: filter.modifier, value: value, candidates: candidates)
        }
    }
}

/// The sequences one source gives its requests, rising, so each view's newest query supersedes its older ones.
nonisolated final class SeamSequence: Sendable {
    /// The last one given.
    private let last = Mutex<UInt64>(0)

    /// The next sequence.
    func next() -> UInt64 {
        last.withLock { value in
            value += 1
            return value
        }
    }
}

/// A seam cursor as the page holds it: the engine, the file and mark it was read in, its own bytes, and the kind, order
/// and text of the request it continues.
nonisolated enum SeamPageCursor {
    /// The page's cursor of `cursor`, made for `request`.
    static func encode(_ cursor: MessagePageCursor, for request: SearchPageRequest) -> SearchPageCursor {
        let parts = [
            cursor.engineName, hex(cursor.snapshot.file), String(cursor.snapshot.mark), hex(cursor.token), "\(request.kind)", "\(request.sort)",
            request.text,
        ]
        return SearchPageCursor(parts.joined(separator: "|"))
    }

    /// The seam's cursor `cursor` holds, when it was made for `request`'s kind, order and text.
    static func decode(_ cursor: SearchPageCursor, for request: SearchPageRequest) -> MessagePageCursor? {
        let parts = cursor.token.split(separator: "|", maxSplits: 6, omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 7, let file = bytes(parts[1]), let mark = Int64(parts[2]),
            let token = bytes(parts[3]), parts[4] == "\(request.kind)", parts[5] == "\(request.sort)", parts[6] == request.text
        else {
            return nil
        }
        return MessagePageCursor(engineName: parts[0], snapshot: MessagePageMoment(file: file, mark: mark), token: token)
    }

    /// `bytes` as lowercase hexadecimal.
    static func hex(_ bytes: [UInt8]) -> String {
        let digits = Array("0123456789abcdef")
        return String(bytes.flatMap { [digits[Int($0 >> 4)], digits[Int($0 & 0x0f)]] })
    }

    /// The bytes of `text`, nil unless it is whole hexadecimal pairs.
    static func bytes(_ text: String) -> [UInt8]? {
        let units = Array(text.utf8)
        guard units.count % 2 == 0 else {
            return nil
        }
        var bytes: [UInt8] = []
        bytes.reserveCapacity(units.count / 2)
        var index = 0
        while index < units.count {
            guard let byte = UInt8(String(decoding: units[index..<index + 2], as: UTF8.self), radix: 16) else {
                return nil
            }
            bytes.append(byte)
            index += 2
        }
        return bytes
    }
}

/// The seam's request as the results source continues it.
nonisolated extension MessagePageRequest {
    /// The same request continuing after `cursor`.
    func continuing(after cursor: MessagePageCursor) -> MessagePageRequest {
        MessagePageRequest(
            typed: typed, query: query, sort: sort, scope: scope, visible: visible, after: cursor, pageSize: pageSize, sequence: sequence)
    }
}
