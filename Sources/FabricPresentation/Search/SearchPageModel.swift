package import FabricSearch
package import FabricCore
package import Foundation
internal import Observation

/// The results page's state (DESIGN.md 3.6.3, 3.6.6): the query as the field holds it, the kind, the sort, the shown
/// page and its counts, read through a `SearchResultsSource`, and the coverage facts given to it.
///
/// The text is the query (Q9, S14): every filter edit the row makes is a new text, handed to `textChanged` so the field
/// shows it, and searched again; a text the field sends is read for its filters the same way. Each search carries a
/// sequence number and only the newest one's page applies (SEARCH-05).
///
/// Typing mistakes (T4, T5): when nothing is found as typed and the source's corrections of the words find something,
/// the corrected query's results show under "Showing results for …"; when fewer than three are found and the
/// corrected query has at least three times as many, the page offers "Did you mean …?".
///
/// ```swift
/// let page = SearchPageModel(source: source, today: { clock.now })
/// page.search("pricing")
/// page.toggle(.hasLink)          // the text becomes "pricing has:link" and the page searches again
/// ```
package final class SearchPageModel: Observable {
    /// Where the pages come from.
    package let source: any SearchResultsSource
    /// Today's date, for "Last 7 Days".
    private let today: () -> Date
    /// The calendar dates are counted in (this Mac's time zone, Q12).
    package let calendar: Calendar
    /// Observation bookkeeping.
    private let registrar = ObservationRegistrar()
    /// The page tasks.
    private let tasks: ModelTasks
    /// The newest search's sequence.
    private var newest: UInt64 = 0
    /// The text.
    private var storedText = SearchFilterText("")
    /// The kind.
    private var storedKind = SearchResultKind.messages
    /// The sort.
    private var storedSort = SearchPageSort.relevance
    /// What the page shows.
    private var storedState = SearchPageState.idle
    /// What was searched.
    private var storedCoverage = SearchCoverageFacts.complete
    /// Whether this account's homeserver has already answered that it does not search.
    private let serverSupport: ServerSearchSupport
    /// The older search offered by the first message page.
    private var olderQuery: SearchQuery?
    /// The next server page or a failed page that can be retried.
    private var olderPager: ServerSearchPager?
    /// Where the explicit older-message request stands.
    private var storedServer = ServerSearchProgress.notOffered
    /// The names of filter values, read once from the popovers' values.
    private var storedNames: [String: String] = [:]
    /// Whether the names were asked for.
    private var namesAsked = false
    /// The words the person chose to search as typed ("Search for “…” instead"): never corrected again (T9).
    private var chosenAsTyped: String?
    /// Whether the person chose the kind listed (the kind chooser): the page never turns to another kind for them.
    private var kindChosen = false
    /// Whether the kind listed is People because a search found people and no message: the next search lists Messages.
    private var turnedToPeople = false
    /// The orders the source honours, as it answered last; every order until then.
    private var storedSorts = SearchPageSort.allCases
    /// The toggles and popovers the source honours, as it answered last; every one until then.
    private var storedFilters = SearchHonouredFilters.every
    /// The messages of the hits as their conversations show them, read once per page by `itemReader`.
    private var storedItems: [EventId: SearchMessageItem] = [:]
    /// Where the hits' messages are read as their conversations show them; none draws each card from its record.
    package var itemReader: (any SearchMessageItemReading)?
    /// Told when a filter edit changed the text, so the field shows the same text (S14).
    package var textChanged: (String) -> Void = { _ in }

    /// A page reading `source`, its "Last 7 Days" counted from `today` in `calendar`, its tasks counted in `census`.
    package init(
        source: any SearchResultsSource, today: @escaping () -> Date, calendar: Calendar = .autoupdatingCurrent, census: ResourceCensus = .standalone(),
        serverSupport: ServerSearchSupport = ServerSearchSupport()
    ) {
        self.source = source
        self.today = today
        self.calendar = calendar
        tasks = ModelTasks(census: census)
        self.serverSupport = serverSupport
    }

    /// The query as the field holds it.
    package var text: SearchFilterText {
        registrar.access(self, keyPath: \.text)
        return storedText
    }

    /// The kind listed.
    package var kind: SearchResultKind {
        registrar.access(self, keyPath: \.kind)
        return storedKind
    }

    /// The order.
    package var sort: SearchPageSort {
        registrar.access(self, keyPath: \.sort)
        return storedSort
    }

    /// What the page shows.
    package var state: SearchPageState {
        registrar.access(self, keyPath: \.state)
        return storedState
    }

    /// The action or status for a search of older messages on the server.
    package var server: ServerSearchProgress {
        registrar.access(self, keyPath: \.server)
        return storedServer
    }

    /// What was and was not searched, from the coverage part (C4 to C10).
    package var coverage: SearchCoverageFacts {
        get {
            registrar.access(self, keyPath: \.coverage)
            return storedCoverage
        }
        set {
            mutate(\.coverage) { storedCoverage = newValue }
        }
    }

    /// The names the chips show for filter values: a user ID's display name, `#alias:server`'s "#name".
    package var names: [String: String] {
        registrar.access(self, keyPath: \.names)
        return storedNames
    }

    /// The orders the sort menu offers: those the source honours (the owner's report of 2026-11-18).
    package var sorts: [SearchPageSort] {
        registrar.access(self, keyPath: \.sorts)
        return storedSorts
    }

    /// The quick toggles and filter popovers the filter row offers: those the source honours (the lead's rule of
    /// 2026-11-18 20:45: a filter the engine answering cannot answer is never shown).
    package var filters: SearchHonouredFilters {
        registrar.access(self, keyPath: \.filters)
        return storedFilters
    }

    /// The shown hits' messages as their conversations show them, by event (the owner's report of 2026-11-18).
    package var items: [EventId: TimelineItem] {
        registrar.access(self, keyPath: \.items)
        return storedItems.mapValues(\.row)
    }

    /// The names for a shown result's mention pills, from its conversation's store.
    package func mentionedNames(of event: EventId) -> [UserId: UserText] {
        registrar.access(self, keyPath: \.items)
        return storedItems[event]?.mentionedNames ?? [:]
    }

    /// The day "Last 7 Days" counts from.
    package var now: Date {
        today()
    }

    /// Searches the field's text. An explicit kind replaces the current kind before the query runs.
    /// Words chosen as typed stay chosen while the text is the same (T9).
    package func search(_ text: String, showing kind: SearchResultKind? = nil) {
        if text != chosenAsTyped {
            chosenAsTyped = nil
        }
        if let kind {
            kindChosen = true
            turnedToPeople = false
            if kind != storedKind {
                mutate(\.kind) { storedKind = kind }
            }
        } else if turnedToPeople {
            turnedToPeople = false
            mutate(\.kind) { storedKind = .messages }
        }
        mutate(\.text) { storedText = SearchFilterText(text) }
        run()
    }

    /// Lists `kind`, keeping the text and the sort.
    package func choose(_ kind: SearchResultKind) {
        kindChosen = true
        turnedToPeople = false
        guard kind != storedKind else {
            return
        }
        mutate(\.kind) { storedKind = kind }
        run()
    }

    /// Orders by `sort`, when the source honours it; the order lasts for the page's life, every later search included.
    package func choose(_ sort: SearchPageSort) {
        guard sort != storedSort, storedSorts.contains(sort) else {
            return
        }
        mutate(\.sort) { storedSort = sort }
        run()
    }

    /// Switches a quick toggle's clause on or off (S13), writing it into the text.
    package func toggle(_ toggle: SearchQuickToggle) {
        let clause = clause(of: toggle)
        let current = storedText
        // A toggle the source does not honour is never switched on; one typed in the text can still be switched off.
        guard storedFilters.toggles.contains(toggle) || current.holds(clause.modifier, clause.value) else {
            return
        }
        if current.holds(clause.modifier, clause.value) {
            edit(current.removing(clause.modifier, clause.value))
        } else if clause.modifier == .after {
            edit(current.replacing(.after, with: clause.value))
        } else {
            edit(current.adding(clause.modifier, clause.value))
        }
    }

    /// Whether `toggle` is on in the text.
    package func isOn(_ toggle: SearchQuickToggle) -> Bool {
        let clause = clause(of: toggle)
        return text.holds(clause.modifier, clause.value)
    }

    /// Checks or unchecks `value` of `modifier` (From, In, With, Mentions: several checked are ORed, Q5).
    package func check(_ modifier: SearchModifier, _ value: String, on: Bool) {
        edit(on ? storedText.adding(modifier, value) : storedText.removing(modifier, value))
    }

    /// Sets `modifier` to `value` alone (the dates and kinds of More).
    package func set(_ modifier: SearchModifier, to value: String) {
        edit(storedText.replacing(modifier, with: value))
    }

    /// Sets the search's dates to `preset` (More's Date, DESIGN.md 3.6.8.3 item 5): every date clause goes, and the
    /// preset's own is written, none for Any Time.
    package func choose(_ preset: SearchDatePreset) {
        var edited = storedText
        for modifier in Self.dateModifiers {
            edited = edited.removingAll(modifier)
        }
        if let clause = clause(of: preset) {
            edited = edited.adding(clause.modifier, clause.value)
        }
        edit(edited)
    }

    /// The Date preset the search's dates are: Any Time with none, nil for dates no preset writes (typed ones).
    package var datePreset: SearchDatePreset? {
        let current = text
        let dates = Self.dateModifiers.flatMap { modifier in current.values(of: modifier).map { (modifier, $0) } }
        guard let only = dates.first else {
            return .anyTime
        }
        guard dates.count == 1 else {
            return nil
        }
        return SearchDatePreset.allCases.first { preset in
            clause(of: preset).map { $0.modifier == only.0 && $0.value == only.1 } ?? false
        }
    }

    /// The modifiers of dates.
    private static let dateModifiers: [SearchModifier] = [.before, .after, .on, .during]

    /// The clause `preset` writes today; none for Any Time.
    private func clause(of preset: SearchDatePreset) -> (modifier: SearchModifier, value: String)? {
        let day = today()
        switch preset {
        case .anyTime: return nil
        case .today: return (.on, "today")
        case .yesterday: return (.on, "yesterday")
        case .last30Days: return (.after, Self.lastDays(30, from: day, calendar: calendar))
        case .thisYear: return (.during, String(calendar.component(.year, from: day)))
        }
    }

    /// Gives the unresolved clause `modifier:value` the value `other` (a closest match the page offers, S7).
    package func resolve(_ modifier: SearchModifier, _ value: String, to other: String) {
        edit(storedText.replacingValue(modifier, value, with: other))
    }

    /// Removes every `modifier` clause (a More chip's `xmark`).
    package func remove(_ modifier: SearchModifier) {
        edit(storedText.removingAll(modifier))
    }

    /// Removes every filter clause and keeps the words (Clear Filters).
    package func clearFilters() {
        edit(storedText.clearingFilters())
    }

    /// Searches `text` as the field would show it: a correction's link. "Search for “seach” instead" chooses the words as
    /// typed, which spelling help never corrects again (T9, its `asTypedByChoice`); "Did you mean" runs the suggestion.
    package func searchInstead(_ text: String, asTyped: Bool) {
        chosenAsTyped = asTyped ? text : nil
        edit(SearchFilterText(text))
        if storedText.text == text, case .shown(let shown) = storedState, shown.correction != nil {
            run()
        }
    }

    /// Reads the values offered under the shown query, distinguishing a failed lookup from a valid empty answer.
    package func offer(_ facet: SearchFilterFacet, typed: String, answer: @escaping (Result<[SearchFacetValue], SearchPageFailure>) -> Void) {
        let source = source
        let request = SearchPageRequest(text: storedText.text, kind: storedKind, sort: storedSort)
        tasks.spawn {
            do throws(SearchPageFailure) {
                answer(.success(try await source.values(of: facet, typed: typed, for: request)))
            } catch {
                answer(.failure(error))
            }
        }
    }

    /// Returns once the model's work has returned (its searches, counts and the popover values asked): the event-driven
    /// wait of a test, as the page's `settled()`.
    package func settled() async {
        await tasks.settled()
    }

    /// Runs the shown query again (Try Again).
    package func retry() {
        run()
    }

    /// Requests a single older page, or retries that page, only after using its button.
    package func searchOlderMessages() {
        guard let query = olderQuery else { return }
        switch storedServer {
        case .offered, .more, .failed: break
        case .notOffered, .searching, .finished, .unsupported: return
        }
        if serverSupport.unsupported {
            showServer(.unsupported)
            return
        }
        let pager = olderPager
        let sequence = newest
        let source = source
        showServer(.searching)
        tasks.spawn { [weak self] in
            let answer = await source.olderMessages(query, using: pager)
            await self?.finishedOlder(answer, sequence: sequence)
        }
    }

    /// Asks for the next page of the shown results.
    package func loadMore() {
        guard case .shown(let shown) = storedState, let cursor = shown.page.next, !shown.loadingMore else {
            return
        }
        let base = shown.searched
        let request = SearchPageRequest(text: base.text, kind: base.kind, sort: base.sort, cursor: cursor, pageSize: base.pageSize)
        let sequence = newest
        mutate(\.state) { storedState = .shown(shown.loading(more: true)) }
        let source = source
        tasks.spawn { [weak self] in
            let result: Result<SearchResultsPage, SearchPageFailure>
            do throws(SearchPageFailure) {
                result = .success(try await source.page(request))
            } catch {
                result = .failure(error)
            }
            await self?.appended(result, sequence: sequence)
        }
    }

    /// The `after:` value "Last 7 Days" writes on `day`: the day before the seventh day back, so today and the six days
    /// before it are in (O2: `after:` leaves out the date typed).
    package static func lastSevenDays(from day: Date, calendar: Calendar) -> String {
        lastDays(7, from: day, calendar: calendar)
    }

    /// The `after:` value of the last `count` days on `day`, today included: the day before the `count`th day back.
    package static func lastDays(_ count: Int, from day: Date, calendar: Calendar) -> String {
        let start = calendar.startOfDay(for: day)
        let before = calendar.date(byAdding: .day, value: -count, to: start) ?? start
        return Self.day(before, calendar: calendar)
    }

    /// `date` as a clause writes a day: `2026-11-09`.
    package static func day(_ date: Date, calendar: Calendar) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        let padded = { (number: Int, width: Int) in String(repeating: "0", count: max(width - String(number).count, 0)) + String(number) }
        return "\(padded(parts.year ?? 0, 4))-\(padded(parts.month ?? 0, 2))-\(padded(parts.day ?? 0, 2))"
    }

    /// The clause `toggle` writes today.
    private func clause(of toggle: SearchQuickToggle) -> (modifier: SearchModifier, value: String) {
        switch toggle {
        case .mentionsMe: (.mentions, "me")
        case .hasLink: (.has, "link")
        case .inThread: (.is, "thread")
        case .lastSevenDays: (.after, Self.lastSevenDays(from: today(), calendar: calendar))
        }
    }

    /// Applies an edit of the row: the field is told the new text and the page searches it.
    private func edit(_ edited: SearchFilterText) {
        guard edited != storedText else {
            return
        }
        if edited.text != chosenAsTyped {
            chosenAsTyped = nil
        }
        if turnedToPeople {
            turnedToPeople = false
            mutate(\.kind) { storedKind = .messages }
        }
        mutate(\.text) { storedText = edited }
        textChanged(edited.text)
        run()
    }

    /// Asks the source which orders it honours, on every first page: the engine answering can change in a session (the
    /// switch to the search file turns on mid-session), so the menu follows it; an order it does not honour is never
    /// asked for.
    private func readSorts() {
        let source = source
        tasks.spawn { [weak self] in
            let honoured = await source.sorts()
            guard let self, !honoured.isEmpty else {
                return
            }
            self.mutate(\.sorts) { self.storedSorts = honoured }
            if !honoured.contains(self.storedSort) {
                self.mutate(\.sort) { self.storedSort = honoured[0] }
                self.run()
            }
        }
    }

    /// Asks the source which toggles and popovers it honours, on every first page, as the sorts are asked: the engine
    /// answering can change in a session, and the filter row follows it.
    private func readFilters() {
        let source = source
        tasks.spawn { [weak self] in
            let honoured = await source.filters()
            guard let self, honoured != self.storedFilters else {
                return
            }
            self.mutate(\.filters) { self.storedFilters = honoured }
        }
    }

    /// Searches the current text, kind and sort as the newest search.
    private func run() {
        readSorts()
        readFilters()
        newest &+= 1
        olderQuery = nil
        olderPager = nil
        showServer(.notOffered)
        let sequence = newest
        let text = storedText
        guard !text.text.trimmingCharacters(in: .whitespaces).isEmpty else {
            mutate(\.state) { storedState = .idle }
            return
        }
        let request = SearchPageRequest(text: text.text, kind: storedKind, sort: storedSort)
        let known: [SearchResultKind: SearchCount] = if case .shown(let shown) = storedState, shown.request.text == text.text { shown.counts } else { [:] }
        mutate(\.state) { storedState = .loading(request, counts: known) }
        let source = source
        let asTyped = chosenAsTyped == text.text
        let mayTurnToPeople = !kindChosen && request.kind == .messages && !text.hasFilters
        tasks.spawn { [weak self] in
            let answer = await Self.answer(request, text: text, asTypedByChoice: asTyped, source: source)
            await self?.finished(request, answer, sequence: sequence)
            // A search that finds no message but finds people lists People (the owner's report of 2026-11-18: Return on a
            // name he never wrote to said "Nothing turned up" while the panel offered the person); never once the person
            // chose a kind, and never for a filtered search, which People does not answer. The empty page shows at once:
            // People may wait on the homeserver's directory, which must never hold the messages' answer.
            guard mayTurnToPeople, case .success(let shown) = answer, shown.items.isEmpty, shown.correction == nil else {
                return
            }
            let people = SearchPageRequest(text: text.text, kind: .people, sort: request.sort)
            if case .success(let found) = await Self.answer(people, text: text, asTypedByChoice: asTyped, source: source), !found.items.isEmpty {
                await self?.finished(people, .success(found), sequence: sequence, turnedToPeople: true)
            }
        }
    }

    /// The first page of `request` with its counts and, for a typing mistake, the correction (T4, T5); none for words the
    /// person chose to search as typed (T9).
    private static func answer(
        _ request: SearchPageRequest, text: SearchFilterText, asTypedByChoice: Bool, source: any SearchResultsSource
    ) async -> Result<SearchPageShown, SearchPageFailure> {
        do throws(SearchPageFailure) {
            let page = try await source.page(request)
            let counts = try await source.counts(request)
            let shown = SearchPageShown(
                request: request, searched: request, page: page, items: page.items, counts: counts, correction: nil,
                loadingMore: false, olderMention: page.olderMention)
            // Names on Conversations and People are not corrected with the messages' word list (T7 is the names').
            guard page.unresolved.isEmpty, page.items.count < SpellingHelp.enoughFound, !asTypedByChoice,
                request.kind == .messages || request.kind == .files
            else {
                return .success(shown)
            }
            let parsed = SearchQueryParser.parse(text.text, dates: QueryDateContext(now: Date(timeIntervalSince1970: 0), timeZone: .gmt))
            guard let other = await SpellingHelp.correctedText(in: parsed, suggestion: { await source.corrections(of: $0).first }) else {
                return .success(shown)
            }
            let otherRequest = request.searching(other)
            if page.items.isEmpty {
                guard let found = try? await source.page(otherRequest), found.unresolved.isEmpty, !found.items.isEmpty else {
                    return .success(shown)
                }
                let otherCounts = (try? await source.counts(otherRequest)) ?? [:]
                return .success(
                    SearchPageShown(
                        request: request, searched: otherRequest, page: found, items: found.items, counts: otherCounts,
                        correction: .showingInstead(corrected: other, typed: text.text), loadingMore: false, olderMention: found.olderMention))
            }
            guard let otherCounts = try? await source.counts(otherRequest) else {
                return .success(shown)
            }
            let mine = Self.number(counts[request.kind])
            let theirs = Self.number(otherCounts[request.kind])
            guard theirs >= SpellingHelp.didYouMeanFactor * max(mine, 1) else {
                return .success(shown)
            }
            // The line names what the link runs: the corrected query, its words in the order typed (T5).
            return .success(shown.correcting(.didYouMean(word: other, suggested: other)))
        } catch {
            return .failure(error)
        }
    }

    /// A count as a number: a bound counts as itself.
    private static func number(_ count: SearchCount?) -> Int {
        switch count {
        case .none: 0
        case .exact(let number), .atLeast(let number): number
        }
    }

    /// Takes a first page: applied only when its search is still the newest.
    private func finished(
        _ request: SearchPageRequest, _ answer: Result<SearchPageShown, SearchPageFailure>, sequence: UInt64, turnedToPeople turned: Bool = false
    ) async {
        guard sequence == newest else { return }
        if turned {
            switch storedServer {
            case .searching, .more, .finished, .failed: return
            case .offered, .notOffered, .unsupported: break
            }
        }
        if case .success(let shown) = answer {
            await readItems(of: shown.items, sequence: sequence)
            guard sequence == newest else { return }
        }
        if turned {
            turnedToPeople = true
            mutate(\.kind) { storedKind = .people }
        }
        switch answer {
        case .success(let shown):
            olderQuery = shown.page.olderQuery
            let progress: ServerSearchProgress = if olderQuery == nil { .notOffered } else if serverSupport.unsupported { .unsupported } else { .offered }
            showServer(progress)
            if let facts = shown.page.coverage {
                // The engine that answered says what it searched, so the note is true for that engine.
                coverage = facts
            }
            mutate(\.state) { storedState = .shown(shown) }
            readNames(for: request)
        case .failure: mutate(\.state) { storedState = .failed(request) }
        }
    }

    /// Applies the server page only while its local query is still the active search.
    private func finishedOlder(_ answer: SearchOlderPage, sequence: UInt64) async {
        if case .failed(.unrecognized, _) = answer {
            serverSupport.markUnsupported()
            if sequence != newest, storedServer == .offered || storedServer == .more { showServer(.unsupported) }
        }
        guard sequence == newest else { return }
        switch answer {
        case .results(let items, let more):
            await readItems(of: items, sequence: sequence)
            guard sequence == newest, case .shown(let shown) = storedState else { return }
            olderPager = more
            mutate(\.state) { storedState = .shown(shown.addingOlder(items)) }
            showServer(more == nil ? .finished : .more)
        case .finished:
            olderPager = nil
            showServer(.finished)
        case .failed(.unrecognized, _):
            olderPager = nil
            showServer(.unsupported)
        case .failed(let failure, let pager):
            olderPager = pager
            showServer(.failed(failure))
        }
    }

    /// Updates the status without replacing the local results or selection.
    private func showServer(_ progress: ServerSearchProgress) {
        guard storedServer != progress else { return }
        mutate(\.server) { storedServer = progress }
    }

    /// Reads each locally available message before its result can show, and each file's message, whose picture its row
    /// draws as the transcript does (C-62). Remote-only hits still use their excerpts.
    private func readItems(of results: [SearchResultItem], sequence: UInt64) async {
        guard let itemReader else {
            return
        }
        let records = results.compactMap { item -> SearchPageRecord? in
            switch item {
            case .message(let hit) where storedItems[hit.record.event] == nil:
                return hit.record
            case .file(let hit) where storedItems[hit.event] == nil:
                guard let sender = hit.sender.user else { return nil }
                return SearchPageRecord(event: hit.event, room: hit.room, sender: sender, threadRoot: nil, kinds: [], text: hit.file.name, sent: hit.sent)
            case .message, .file, .conversation, .person:
                return nil
            }
        }
        guard !records.isEmpty else {
            return
        }
        var seen: Set<EventId> = []
        let read = await itemReader.items(of: records.filter { seen.insert($0.event).inserted })
        guard sequence == newest, !read.isEmpty else { return }
        mutate(\.items) { storedItems.merge(read) { _, new in new } }
    }

    /// Reads the names of every person and conversation the popovers offer, once.
    private func readNames(for request: SearchPageRequest) {
        guard !namesAsked else {
            return
        }
        namesAsked = true
        let source = source
        tasks.spawn { [weak self] in
            let people = (try? await source.values(of: .people, typed: "", for: request)) ?? []
            let conversations = (try? await source.values(of: .conversations, typed: "", for: request)) ?? []
            var found: [String: String] = [:]
            for value in people + conversations {
                found[value.value] = value.name
            }
            self?.mutate(\.names) { self?.storedNames = found }
        }
    }

    /// Takes a later page: appended only while its search is still the one shown.
    private func appended(_ result: Result<SearchResultsPage, SearchPageFailure>, sequence: UInt64) async {
        guard sequence == newest, case .shown(let shown) = storedState else {
            return
        }
        switch result {
        case .success(let page):
            await readItems(of: page.items, sequence: sequence)
            guard sequence == newest, case .shown(let current) = storedState else { return }
            mutate(\.state) { storedState = .shown(current.appending(page)) }
        case .failure(.cursorExpired): run()
        case .failure: mutate(\.state) { storedState = .shown(shown.loading(more: false)) }
        }
    }

    /// Changes one stored value, telling observers.
    private func mutate<Value>(_ path: KeyPath<SearchPageModel, Value>, _ change: () -> Void) {
        registrar.withMutation(of: self, keyPath: path, change)
    }
}

/// The Date choices of More (DESIGN.md 3.6.8.3 item 5). Custom Range… (two date pickers in a sheet) is not drawn yet.
nonisolated package enum SearchDatePreset: Sendable, Hashable, CaseIterable {
    /// No date clause.
    case anyTime
    /// `on:today`.
    case today
    /// `on:yesterday`.
    case yesterday
    /// `after:` the day before the thirtieth day back.
    case last30Days
    /// `during:` this year.
    case thisYear
}

/// The quick toggles of the filter row (S13).
nonisolated package enum SearchQuickToggle: Sendable, Hashable, CaseIterable {
    /// `mentions:me`.
    case mentionsMe
    /// `has:link`.
    case hasLink
    /// `is:thread`.
    case inThread
    /// `after:` the day before the seventh day back.
    case lastSevenDays
}

/// What the results page shows.
package enum SearchPageState {
    /// No query.
    case idle
    /// The first page of this request is on its way; the counts already known for the same text stay.
    case loading(SearchPageRequest, counts: [SearchResultKind: SearchCount])
    /// A page is shown.
    case shown(SearchPageShown)
    /// The index could not answer this request (Try Again).
    case failed(SearchPageRequest)
}

/// A shown page, the pages loaded after it, its counts and correction.
package struct SearchPageShown {
    /// The request as typed.
    package let request: SearchPageRequest
    /// The request whose results are listed: the corrected one under "Showing results for …".
    package let searched: SearchPageRequest
    /// The newest page: its ranking bound, unresolved filters and cursor.
    package let page: SearchResultsPage
    /// Every item loaded so far.
    package let items: [SearchResultItem]
    /// Each kind's count.
    package let counts: [SearchResultKind: SearchCount]
    /// The correction shown, if any.
    package let correction: SearchPageCorrection?
    /// Whether the next page is on its way.
    package let loadingMore: Bool

    /// Whether any page currently listed contains an approximate older mention.
    package let olderMention: Bool

    /// The source's count when available. Loaded results are only a lower bound while more pages may exist.
    package var resultCount: SearchCount {
        if request.kind == .messages, items.contains(where: Self.isServerOnly) {
            if page.next == nil && page.ranked == .everyMatch { return .exact(items.count) }
            let localCount: Int = switch counts[.messages] {
            case .exact(let count)?, .atLeast(let count)?: count
            case nil: 0
            }
            return .atLeast(max(items.count, localCount))
        }
        if let count = counts[request.kind] {
            return count
        }
        return page.next == nil && page.ranked == .everyMatch ? .exact(items.count) : .atLeast(items.count)
    }

    /// The same page, loading more or not.
    func loading(more: Bool) -> SearchPageShown {
        SearchPageShown(
            request: request, searched: searched, page: page, items: items, counts: counts, correction: correction,
            loadingMore: more, olderMention: olderMention)
    }

    /// The same results with `next` appended.
    func appending(_ next: SearchResultsPage) -> SearchPageShown {
        SearchPageShown(
            request: request, searched: searched, page: next, items: merging(next.items), counts: counts, correction: correction,
            loadingMore: false, olderMention: olderMention || next.olderMention)
    }

    /// Adds the server's newest page without changing the local cursor or selected order.
    func addingOlder(_ older: [SearchResultItem]) -> SearchPageShown {
        SearchPageShown(
            request: request, searched: searched, page: page, items: merging(older), counts: counts, correction: correction,
            loadingMore: loadingMore, olderMention: olderMention)
    }

    /// Keeps locally found matches where both sources return them, and preserves their order under Most Relevant.
    private func merging(_ added: [SearchResultItem]) -> [SearchResultItem] {
        let all = items + added
        guard request.kind == .messages, all.contains(where: Self.isServerOnly) else { return all }
        let local = all.filter { !Self.isServerOnly($0) }
        let server = all.filter(Self.isServerOnly)
        var seen = Set<EventId>()
        let unique = (local + server).compactMap { item -> SearchMessageResult? in
            guard case .message(let hit) = item, seen.insert(hit.record.event).inserted else { return nil }
            return hit
        }
        let sorted: [SearchMessageResult] = switch request.sort {
        case .relevance: unique
        case .newest: unique.sorted { $0.record.sent > $1.record.sent }
        case .oldest: unique.sorted { $0.record.sent < $1.record.sent }
        }
        return sorted.map(SearchResultItem.message)
    }

    /// Whether the message was found only on the server.
    private static func isServerOnly(_ item: SearchResultItem) -> Bool {
        guard case .message(let hit) = item else { return false }
        return hit.found == .serverOnly
    }

    /// The same results offering `correction`.
    func correcting(_ correction: SearchPageCorrection) -> SearchPageShown {
        SearchPageShown(
            request: request, searched: searched, page: page, items: items, counts: counts, correction: correction,
            loadingMore: loadingMore, olderMention: olderMention)
    }
}
