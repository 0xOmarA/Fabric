package import FabricCore
package import FabricE2EE
package import FabricSearch
package import FabricStore
package import Foundation
internal import FabricProtocol
internal import FabricSync
internal import Synchronization

/// Pages the account’s local history and directory. A cursor belongs to a single kind, order and query.
/// Missing or ambiguous filters stay visible with their candidate values, so the user can resolve them.
nonisolated package struct SeamResultsSource: SearchResultsSource {
    /// The maximum number of local directory matches before adding suggestions.
    static let directoryLimit = 24
    /// The most filter values a popover offers.
    static let valueLimit = 8

    /// The account's message search.
    let search: AccountMessageSearch
    /// The view's pages of messages, of files and of counts, each with its own sequence, so a page of one kind never
    /// supersedes a page of another.
    let messagePages: any MessageSearchPaging
    /// The files kind's pages.
    let filePages: any MessageSearchPaging
    /// The counts' pages.
    let countPages: any MessageSearchPaging
    /// The people and conversations of the account, for filters and popovers.
    let resolver: DirectoryValueResolver
    /// Room and people matches are local. Only opening the People tab can query the homeserver.
    private let people: AccountSearchPeople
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
        search: AccountMessageSearch, resolver: DirectoryValueResolver, people: AccountSearchPeople, readers: ReaderPool, own: OwnDevice,
        locale: Locale, title: @escaping @Sendable (RoomTitle) -> String, dates: @escaping @Sendable () -> QueryDateContext
    ) {
        self.search = search
        messagePages = search.pager()
        filePages = search.pager()
        countPages = search.pager()
        self.resolver = resolver
        self.people = people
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
            return SearchResultsPage(items: await peopleResults(request, counting: false).items)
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
        counts[.people] = await peopleResults(request, counting: true).count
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
                let rooms = try await people.local.includingGroupTitles(
                    found.map(\.roomID), matching: UserText(text), limit: Self.valueLimit, title: roomReader.groupTitle)
                let facts = try await readConversations(of: rooms)
                return facts.map {
                    SearchFacetValue(value: $0.room.rawValue, name: $0.name, mark: .room($0.mark), recent: false, address: $0.addresses.first)
                }
            }
        } catch {
            throw .unavailable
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
        // Resolution can finish out of order. An older search must never
        // acquire a newer pager sequence just because its lookup took longer.
        let order = sequence.next()
        let files = request.kind == .files
        let filters = files ? await search.abilities(.account, visible: .everything).contains(.hasFile) : true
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
            pageSize: request.pageSize, sequence: order, interactive: true)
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
        // A sort change may have replaced this page during resolution.
        guard !Task.isCancelled else { throw .unavailable }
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
        let next = answer.next.map { SeamPageCursor.encode($0, for: request) }
        let older = Set(answer.hits.lazy.filter(\.olderMention).map(\.event))
        let showsOlder = described.contains { item in
            switch item {
            case .message(let message): older.contains(message.record.event)
            case .file(let file): older.contains(file.event)
            case .conversation, .person: false
            }
        }
        return SearchResultsPage(
            items: described, ranked: Self.bound(answer.ranked), next: next, coverage: facts, olderMention: showsOlder)
    }


    /// The items of `hits` as `kind` lists them, read in one snapshot; an unreadable store lists the hits by their
    /// records alone.
    func described(_ hits: [MessagePageHit], kind: SearchResultKind, keepsFiles: Bool, query: String) async -> [SearchResultItem] {
        let reader = RoomReader(account: own, locale: locale, title: title)
        let device = device
        let classifier = EventClassifier(
            account: device.user, thread: .main, serverNotices: .untagged, formatter: TimeFormatter(calendar: .autoupdatingCurrent, locale: locale))
        let kept = hits
        do {
            return try await readers.read { snapshot throws(StoreFailure) -> [SearchResultItem] in
                var messages = SearchHitReader(rooms: reader, own: device)
                var items: [SearchResultItem] = []
                for hit in kept {
                    if Task.isCancelled { break }
                    let (room, source) = try messages.read(hit.event, room: hit.room, in: snapshot)
                    if case .stored(let event) = source {
                        let name = event.senderName.displayText(for: event.sender)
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
                            bodyStyle: bodyStyle, photo: event.senderAvatar))
                    } else if !keepsFiles, let sender = hit.sender {
                        let name = try RoomSummaryRead.memberName(of: sender, in: hit.room, snapshot: snapshot).displayText(for: sender)
                        let photo = try RoomSummaryRead.memberAvatar(of: sender, in: hit.room, snapshot: snapshot)
                        items.append(Self.item(of: hit, kind: kind, query: query, sender: sender, name: name, room: room, threadRoot: hit.threadRoot, photo: photo))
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
                    Self.item(of: hit, kind: kind, query: query, sender: sender, name: sender.rawValue, room: Self.unknownRoom(hit.room), threadRoot: hit.threadRoot)
                }
            }
        }
    }

    /// One hit of `sender`, named `name` in its conversation and in the thread of `threadRoot`, as `kind` lists it.
    static func item(
        of hit: MessagePageHit, kind: SearchResultKind, query: String, sender user: UserId, name: String, room: SearchConversation, threadRoot: EventId?,
        authenticity: AuthenticityMark? = nil, bodyStyle: MessageStyle = .text, photo: MxcUri? = nil
    ) -> SearchResultItem {
        let sender = SearchSender(user: user, name: name, photo: photo)
        let record = SearchPageRecord(
            event: hit.event, room: hit.room, sender: user, threadRoot: threadRoot,
            kinds: hit.kinds, text: hit.text.revealForDisplay(), sent: Date(timeIntervalSince1970: Double(hit.key.milliseconds) / 1_000))
        let matches = spans(marks: hit.marks, in: record.text, query: query)
        switch kind {
        case .files:
            let file = SearchAttachment(name: record.text, kind: hit.kinds.contains(.image) ? .visual : .document)
            return .file(SearchFileHit(
                event: hit.event, room: hit.room, file: file, sender: sender, roomName: room.name, sent: record.sent,
                matches: matches, roomAddress: room.address, thread: record.thread))
        case .messages, .conversations, .people:
            let context = room.context(inThread: threadRoot != nil, sender: sender)
            return .message(
                SearchMessageResult(
                    record: record, matches: matches, senderName: sender.name, context: context,
                    standing: hit.standing, authenticity: authenticity, bodyStyle: bodyStyle, senderPhoto: photo, roomAddress: room.address))
        }
    }

    /// Keeps the engine's graded spans or finds the earlier index's folded terms in the displayed text.
    static func spans(marks: MessageHitMarks, in text: String, query: String) -> [SearchMatchSpan] {
        if case .spans(let spans) = marks {
            return spans.compactMap { span in
                SearchMatchGrade(rawValue: span.grade.rawValue).map { SearchMatchSpan(span.range, grade: $0) }
            }
        }
        return SearchMarks.ranges(in: text, query: query, rule: .message).map { range in
            let span = NSRange(range, in: text)
            return SearchMatchSpan(span.location..<NSMaxRange(span), grade: .folded)
        }
    }

    /// A conversation the store could not describe: its ID and a private room's mark.
    static func unknownRoom(_ room: RoomId) -> SearchConversation {
        SearchConversation(room: room, name: room.rawValue, mark: .privateRoom, line: .members(0), membership: .other, encrypted: nil, photo: nil)
    }

    // MARK: - Coverage

    /// The share of messages searchable while search prepares, below 100: nil when nothing prepares or when every message
    /// is searchable already, so a small account searched whole never reads "99% of messages are searchable so far"
    /// (N28S-1).
    package static func indexingPercent(of preparing: SearchPreparing?) -> Int? {
        guard let preparing, preparing.total > 0, preparing.searchable < preparing.total else {
            return nil
        }
        return min(99, preparing.searchable * 100 / preparing.total)
    }

    /// The coverage note's facts of an answer's coverage, every incomplete conversation named from the store: Show
    /// Conversations lists them all, never a sample (C4).
    func facts(of report: SearchCoverageReport) async -> SearchCoverageFacts {
        var facts = SearchCoverageFacts()
        facts.indexingPercent = Self.indexingPercent(of: report.preparing)
        facts.queued = report.incomplete.reduce(0) { $0 + $1.queued }
        let waiting = report.incomplete.filter { $0.waitingForKeys > 0 }
        if !waiting.isEmpty {
            facts.waitingForKeys = SearchUnreadMessages(messages: waiting.reduce(0) { $0 + $1.waitingForKeys }, conversations: waiting.count)
        }
        let unreadable = report.incomplete.filter { $0.unreadable > 0 }
        if !unreadable.isEmpty {
            facts.neverReadable = SearchUnreadMessages(messages: unreadable.reduce(0) { $0 + $1.unreadable }, conversations: unreadable.count)
        }
        let limited = Self.limits(of: report)
        let named = await conversations(of: limited.map(\.room))
        let rooms = Dictionary(named.map { ($0.room, $0) }, uniquingKeysWith: { first, _ in first })
        var short = 0
        var oldest: Date?
        for (room, limit) in limited {
            let info = rooms[room]
            var loadable = info?.membership == .joined && info?.mark != .space
            switch limit {
            case .searchedBack(let date):
                short += 1
                oldest = max(oldest ?? date, date)
            case .notDownloaded:
                // A forgotten room can retain an empty search record. There is no timeline to open or page.
                if info?.membership == .other { continue }
                short += 1
            case .waitingForKeys: loadable = false
            }
            facts.incomplete.append(SearchIncompleteConversation(
                room: room, name: info?.name ?? title(.sentence(.unnamed)), limit: limit, canLoadHistory: loadable))
        }
        if short > 0 { facts.downloading = SearchShortHistory(oldest: oldest, conversations: short) }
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
        // Indexing work never calls for a recovery key. Prefer a real key gap when both limits apply.
        if conversation.waitingForKeys > 0 { return .waitingForKeys(messages: conversation.waitingForKeys) }
        switch conversation.searchedBack {
        case .back(let instant)?, .notDownloaded(let instant)?: return .searchedBack(to: TimeFormatter.date(of: instant))
        case .nothing?: return .notDownloaded
        case .all?, nil: break
        }
        return conversation.history == .gapsRemain ? .notDownloaded : nil
    }

    // MARK: - Conversations and people

    /// The conversations whose shown name matches `text`, best first; none for a query with a filter.
    func conversations(matching text: String) async -> [SearchConversationHit] {
        guard let words = Self.plainWords(of: SearchFilterText(text)) else {
            return []
        }
        let rooms: [RoomId]
        do throws(StoreFailure) {
            rooms = try await roomReader.rooms(matching: words.joined(separator: " "), in: people.local, limit: Self.directoryLimit)
        } catch {
            return []
        }
        return await conversations(of: rooms).filter { $0.membership != .other }.map {
            SearchConversationHit(conversation: $0, matches: Self.beginnings(of: words, in: $0.name))
        }
    }

    /// Quoted and wildcard terms can make the directory query differ from the plain suggestion words.
    /// Reuse its matches when the words agree. Suggestions can include the account itself, after other locals.
    /// Only the first page asks the server. Counts are always local, even for accounts with remote search.
    private func peopleResults(_ request: SearchPageRequest, counting: Bool) async -> (items: [SearchResultItem], count: SearchCount) {
        let query = SearchFilterText(request.text)
        guard !query.hasFilters else { return ([], .exact(0)) }
        let words = Self.plainWords(of: query) ?? []
        let text = words.joined(separator: " ")
        let local: [LocalPerson]? = text.isEmpty ? [] : (try? await people.local.people(matching: UserText(text), limit: Self.directoryLimit))
        var seen = Set<UserId>()
        var items: [SearchResultItem] = []
        for person in local ?? [] where person.user != own && seen.insert(person.user).inserted {
            if counting { continue }
            let name = person.displayName(matching: text) ?? Self.localPart(of: person.user)
            items.append(.person(SearchPersonHit(user: person.user, name: name, matches: Self.beginnings(of: words, in: name))))
        }
        let full = seen.count >= Self.directoryLimit
        let terms = query.words.joined(separator: " ")
        if !terms.isEmpty, counting || request.cursor == nil {
            var suggestions: [SearchPerson]
            if let local, text == terms {
                suggestions = local.prefix(AccountSearchPeople.limit).filter { !seen.contains($0.user) }.map { $0.searchPerson(matching: text) }
            } else {
                suggestions = await people.known(matching: terms)
            }
            if !counting { suggestions += await people.directory(matching: terms) ?? [] }
            for person in suggestions where seen.insert(person.user).inserted {
                if counting { continue }
                items.append(.person(SearchPersonHit(user: person.user, name: person.name, matches: Self.spans(of: terms, in: person.name))))
            }
        }
        return (items, full ? .atLeast(seen.count) : .exact(seen.count))
    }

    /// Where each of `words` is found in `name`, case and accents folded: a word's beginning, or a part of it.
    static func spans(of words: String, in name: String) -> [SearchMatchSpan] {
        let text = name as NSString
        return words.split(separator: " ").compactMap { word in
            let found = text.range(of: String(word), options: [.caseInsensitive, .diacriticInsensitive])
            guard found.location != NSNotFound else {
                return nil
            }
            let atStart = found.location == 0 || text.substring(with: NSRange(location: found.location - 1, length: 1)) == " "
            return SearchMatchSpan(found.location..<(found.location + found.length), grade: atStart ? .beginning : .part)
        }
    }

    /// The facts of `rooms`, in order; none when the store cannot be read.
    func conversations(of rooms: [RoomId]) async -> [SearchConversation] {
        (try? await readConversations(of: rooms)) ?? []
    }

    private var roomReader: RoomReader { RoomReader(account: own, locale: locale, title: title) }

    /// Reads the actual directory answer, preserving failure for a visible filter lookup.
    private func readConversations(of rooms: [RoomId]) async throws(StoreFailure) -> [SearchConversation] {
        guard !rooms.isEmpty else { return [] }
        let reader = roomReader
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
    static func plainWords(of text: SearchFilterText) -> [String]? {
        var words: [String] = []
        for clause in text.clauses {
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
        return SearchNameWord.split(name).compactMap { word in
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
            cursor.engineName, Hexadecimal.encode(cursor.snapshot.file), String(cursor.snapshot.mark), Hexadecimal.encode(cursor.token), "\(request.kind)", "\(request.sort)",
            request.text,
        ]
        return SearchPageCursor(parts.joined(separator: "|"))
    }

    /// The seam's cursor `cursor` holds, when it was made for `request`'s kind, order and text.
    static func decode(_ cursor: SearchPageCursor, for request: SearchPageRequest) -> MessagePageCursor? {
        let parts = cursor.token.split(separator: "|", maxSplits: 6, omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 7, let file = Hexadecimal.decodeStoredPairs(parts[1]), let mark = Int64(parts[2]),
            let token = Hexadecimal.decodeStoredPairs(parts[3]), parts[4] == "\(request.kind)", parts[5] == "\(request.sort)", parts[6] == request.text
        else {
            return nil
        }
        return MessagePageCursor(engineName: parts[0], snapshot: MessagePageMoment(file: file, mark: mark), token: token)
    }
}

/// The seam's request as the results source continues it.
nonisolated extension MessagePageRequest {
    /// The same request continuing after `cursor`.
    func continuing(after cursor: MessagePageCursor) -> MessagePageRequest {
        MessagePageRequest(
            typed: typed, query: query, sort: sort, scope: scope, visible: visible, after: cursor, pageSize: pageSize, sequence: sequence,
            interactive: interactive)
    }
}

/// Highlight ranges use UTF-16 offsets. Surrogate pairs separate words, as they do
/// in the directory's existing name highlights.
nonisolated package struct SearchNameWord {
    package let lowered: String
    package let folded: String
    package let range: Range<Int>

    package static func split(_ text: String) -> [Self] {
        let string = text as NSString
        var words: [Self] = []
        var start = 0
        let letters = CharacterSet.alphanumerics
        for (i, unit) in text.utf16.enumerated() {
            if let scalar = Unicode.Scalar(unit), letters.contains(scalar) { continue }
            if start < i { words.append(Self(string, start..<i)) }
            start = i + 1
        }
        if start < string.length { words.append(Self(string, start..<string.length)) }
        return words
    }

    private init(_ string: NSString, _ range: Range<Int>) {
        self.range = range
        lowered = string.substring(with: NSRange(range)).lowercased()
        folded = lowered.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil).lowercased()
    }
}
