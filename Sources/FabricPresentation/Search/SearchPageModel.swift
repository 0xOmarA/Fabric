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
    /// Today's date, for "Last 7 Days" and the days Custom Range… starts on.
    package let today: () -> Date
    /// The calendar dates are counted in (this Mac's time zone, Q12).
    package let calendar: Calendar
    /// Observation bookkeeping.
    private let registrar = ObservationRegistrar()
    private let tasks: ModelTasks
    private var firstPageTask: ModelTask?
    /// The newest search's sequence.
    private var newest: UInt64 = 0
    /// A commit during a page read needs one more snapshot once those rows are in place.
    private var indexChanged = false
    private var readingIndex: UInt64?
    private var storedText = SearchFilterText("")
    private var storedKind = SearchResultKind.messages
    private var storedSort = SearchPageSort.relevance
    private var storedState = SearchPageState.idle
    /// What was searched.
    private var storedCoverage = SearchCoverageFacts.complete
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
    /// The text each stored message was read with: a hit whose text differs (the message was edited since, row H16) is
    /// read again, so its card never draws the message as it was before the edit.
    private var storedItemTexts: [EventId: String] = [:]
    /// Where the hits' messages are read as their conversations show them; none draws each card from its record.
    package var itemReader: (any SearchMessageItemReading)?
    /// Told when a filter edit changed the text, so the field shows the same text (S14).
    package var textChanged: (String) -> Void = { _ in }

    /// A page reading `source`, its "Last 7 Days" counted from `today` in `calendar`.
    package init(
        source: any SearchResultsSource, today: @escaping () -> Date, calendar: Calendar = .autoupdatingCurrent, taskActivity: Activity = .current
    ) {
        self.source = source
        self.today = today
        self.calendar = calendar
        tasks = ModelTasks(taskActivity: taskActivity)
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

    package var state: SearchPageState {
        registrar.access(self, keyPath: \.state)
        return storedState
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

    /// A single row lookup during layout must not copy every result on the page.
    package func item(of event: EventId) -> TimelineItem? {
        registrar.access(self, keyPath: \.items)
        return storedItems[event]?.row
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

    /// Searches the days from `first` through `last` (Custom Range…, C-197), in place of any dates: `on:` the day when
    /// both are the same day, else `after:` the day before the first and `before:` the day after the last (O2: both
    /// leave out the day they name), so both days are in. Days given the wrong way round are swapped.
    package func choose(from first: Date, through last: Date) {
        var edited = storedText
        for modifier in Self.dateModifiers {
            edited = edited.removingAll(modifier)
        }
        let start = calendar.startOfDay(for: min(first, last))
        let end = calendar.startOfDay(for: max(first, last))
        if start == end {
            edited = edited.adding(.on, Self.day(start, calendar: calendar))
        } else {
            let before = calendar.date(byAdding: .day, value: -1, to: start) ?? start
            let after = calendar.date(byAdding: .day, value: 1, to: end) ?? end
            edited = edited.adding(.after, Self.day(before, calendar: calendar)).adding(.before, Self.day(after, calendar: calendar))
        }
        edit(edited)
    }

    /// The days the search's dates cover when they are a range Custom Range… writes (an `after:` day with a `before:` day
    /// after it, or `on:` a day), from the first day searched to the last; nil for any other dates and for none.
    package var customRange: ClosedRange<Date>? {
        let current = text
        let dates = Self.dateModifiers.flatMap { modifier in current.values(of: modifier).map { (modifier, $0) } }
        if dates.count == 1, dates[0].0 == .on, let day = Self.date(of: dates[0].1, calendar: calendar) {
            return day...day
        }
        guard dates.count == 2, let after = dates.first(where: { $0.0 == .after }).flatMap({ Self.date(of: $0.1, calendar: calendar) }),
            let before = dates.first(where: { $0.0 == .before }).flatMap({ Self.date(of: $0.1, calendar: calendar) }),
            let first = calendar.date(byAdding: .day, value: 1, to: after), let last = calendar.date(byAdding: .day, value: -1, to: before), first <= last
        else {
            return nil
        }
        return first...last
    }

    /// The start of the day a clause writes as `2026-11-09`; nil for any other value.
    static func date(of value: String, calendar: Calendar) -> Date? {
        let parts = value.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 3, parts[0].count == 4, parts[1].count == 2, parts[2].count == 2,
            let year = Int(parts[0]), let month = Int(parts[1]), let day = Int(parts[2])
        else {
            return nil
        }
        let components = DateComponents(year: year, month: month, day: day)
        guard let date = calendar.date(from: components), Self.day(date, calendar: calendar) == value else {
            return nil
        }
        return date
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

    /// The index can return the same hits after a reaction or reply. Re-read
    /// just those rows even if the message body and the result order agree.
    package func noteIndexChange(related events: Set<EventId> = []) {
        indexChanged = true
        for event in events { storedItemTexts[event] = nil }
    }

    /// A saved zero is not a confirmed answer after messages arrived.
    package var needsIndexRefresh: Bool {
        guard indexChanged, readingIndex != newest, case .shown(let shown) = storedState else { return false }
        return shown.request.kind == .messages || shown.request.kind == .files
    }

    /// Re-read the loaded portion if needed without clearing a page somebody is reading.
    package func refreshIfReady() async {
        let sequence = newest
        guard indexChanged, readingIndex != sequence else { return }
        readingIndex = sequence
        defer { if readingIndex == sequence { readingIndex = nil } }
        while indexChanged, newest == sequence, !Task.isCancelled, case .shown(let before) = storedState,
            before.request.kind == .messages || before.request.kind == .files, !before.loadingMore {
            indexChanged = false
            await refresh(before)
        }
    }

    private func refresh(_ before: SearchPageShown) async {
        let sequence = newest
        let source = source
        let request = before.searched
        let depth = max(request.pageSize, before.items.count)
        let first = SearchPageRequest(text: request.text, kind: request.kind, sort: request.sort, pageSize: depth)
        guard let updated = try? await source.page(first), sequence == newest, !Task.isCancelled else { return }
        if let facts = updated.coverage, facts != coverage { coverage = facts }
        if updated.items == before.items {
            if storedItemTexts.count < storedItems.count {
                await readItems(of: updated.items, sequence: sequence)
            }
            return
        }
        await readItems(of: updated.items, sequence: sequence)
        guard sequence == newest, !Task.isCancelled, case .shown(let current) = storedState, current.searched == request else { return }
        // The person can reach the next page while the refresh or its message details
        // are being read. Never replace a longer page with a shorter snapshot.
        guard !current.loadingMore, current.items == before.items else {
            indexChanged = true
            return
        }
        let shown = SearchPageShown(request: before.request, searched: request, page: updated, items: updated.items,
                                   counts: [:], correction: current.correction, loadingMore: false, olderMention: updated.olderMention)
        mutate(\.state) { storedState = .shown(shown) }
        guard let counts = try? await source.counts(request), sequence == newest, case .shown(let latest) = storedState,
              latest.searched == request else { return }
        mutate(\.state) { storedState = .shown(latest.details(counts: counts, correction: latest.correction)) }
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
        firstPageTask?.cancel()
        readSorts()
        readFilters()
        newest &+= 1
        indexChanged = false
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
        firstPageTask = tasks.spawnCancellable { [weak self] in
            let answer = await Self.answer(request, text: text, asTypedByChoice: asTyped, source: source) { shown in
                await self?.finished(request, .success(shown), sequence: sequence)
            }
            await self?.finishDetails(request, answer, sequence: sequence)
            // A search that finds no message but finds people lists People (the owner's report of 2026-11-18: Return on a
            // name he never wrote to said "Nothing turned up" while the panel offered the person); never once the person
            // chose a kind, and never for a filtered search, which People does not answer. The empty page shows at once:
            // People may wait on the homeserver's directory, which must never hold the messages' answer.
            if mayTurnToPeople, !Task.isCancelled, case .success(let shown) = answer, shown.items.isEmpty, shown.correction == nil,
                case .shown(let current) = self?.storedState, current.items.isEmpty {
                let people = SearchPageRequest(text: text.text, kind: .people, sort: request.sort)
                if case .success(let found) = await Self.answer(people, text: text, asTypedByChoice: asTyped, source: source), !found.items.isEmpty {
                    await self?.finished(people, .success(found), sequence: sequence, turnedToPeople: true)
                }
            }
        }
    }

    /// The first page of `request` with its counts and, for a typing mistake, the correction (T4, T5); none for words the
    /// person chose to search as typed (T9).
    private static func answer(
        _ request: SearchPageRequest, text: SearchFilterText, asTypedByChoice: Bool, source: any SearchResultsSource,
        first: ((SearchPageShown) async -> Void)? = nil
    ) async -> Result<SearchPageShown, SearchPageFailure> {
        do throws(SearchPageFailure) {
            let page = try await source.page(request)
            // A real match is useful immediately. A zero, however, can be replaced by the
            // local spelling lookup. Do not paint or announce an empty page in between.
            func alternative() async -> SearchPageRequest? {
                guard !Task.isCancelled, page.unresolved.isEmpty, page.items.count < SpellingHelp.enoughFound,
                    !asTypedByChoice, request.kind == .messages || request.kind == .files else { return nil }
                let parsed = SearchQueryParser.parse(text.text, dates: QueryDateContext(now: Date(timeIntervalSince1970: 0), timeZone: .gmt))
                let suggestion = await SpellingHelp.correctedText(in: parsed, suggestion: { await source.corrections(of: $0).first })
                return suggestion.map { request.searching($0) }
            }
            let firstPage: SearchPageShown
            if page.items.isEmpty, let other = await alternative(), !Task.isCancelled,
                let found = try? await source.page(other), found.unresolved.isEmpty, !found.items.isEmpty
            {
                firstPage = SearchPageShown(
                    request: request, searched: other, page: found, items: found.items, counts: [:],
                    correction: .showingInstead(corrected: other.text, typed: text.text), loadingMore: false, olderMention: found.olderMention)
            } else {
                firstPage = SearchPageShown(
                    request: request, searched: request, page: page, items: page.items, counts: [:], correction: nil,
                    loadingMore: false, olderMention: page.olderMention)
            }
            guard !Task.isCancelled else { return .success(firstPage) }
            await first?(firstPage)
            guard !Task.isCancelled else { return .success(firstPage) }
            let counts = (try? await source.counts(firstPage.searched)) ?? [:]
            let shown = firstPage.details(counts: counts, correction: firstPage.correction)
            guard !page.items.isEmpty, let otherRequest = await alternative() else {
                return .success(shown)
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
            return .success(shown.correcting(.didYouMean(word: otherRequest.text, suggested: otherRequest.text)))
        } catch {
            return .failure(error)
        }
    }

    /// Adds counts or spelling help without replacing a page the person has already extended or refreshed.
    private func finishDetails(_ request: SearchPageRequest, _ answer: Result<SearchPageShown, SearchPageFailure>, sequence: UInt64) async {
        guard sequence == newest, !Task.isCancelled else { return }
        if case .success(let details) = answer, case .shown(let shown) = storedState, shown.searched == details.searched {
            // Live results can have their own, newer counts by the time the original totals arrive.
            guard shown.counts.isEmpty || shown.items == details.items else { return }
            mutate(\.state) { storedState = .shown(shown.details(counts: details.counts, correction: details.correction)) }
        } else if case .shown(let shown) = storedState, !shown.items.isEmpty {
            return
        } else {
            await finished(request, answer, sequence: sequence)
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
        if case .success(let shown) = answer {
            await readItems(of: shown.items, sequence: sequence, replacing: true)
            guard sequence == newest else { return }
        }
        if turned {
            // A message can arrive while the directory is answering.
            guard case .shown(let current) = storedState, current.items.isEmpty else { return }
            turnedToPeople = true
            mutate(\.kind) { storedKind = .people }
        }
        switch answer {
        case .success(let shown):
            if let facts = shown.page.coverage {
                // The engine that answered says what it searched, so the note is true for that engine.
                coverage = facts
            }
            mutate(\.state) { storedState = .shown(shown) }
            readNames(for: request)
            await refreshIfReady()
        case .failure: mutate(\.state) { storedState = .failed(request) }
        }
    }

    /// Reads each locally available message before its result can show, and each file's message, whose picture its row
    /// draws as the transcript does (C-62).
    private func readItems(of results: [SearchResultItem], sequence: UInt64, replacing: Bool = false) async {
        guard let itemReader else { return }
        if replacing { storedItemTexts.removeAll() }
        let records = results.compactMap { item -> SearchPageRecord? in
            switch item {
            case .message(let hit) where storedItemTexts[hit.record.event] != hit.record.text:
                return hit.record
            case .file(let hit) where storedItemTexts[hit.event] != hit.file.name:
                guard let sender = hit.sender.user else { return nil }
                return SearchPageRecord(event: hit.event, room: hit.room, sender: sender, threadRoot: nil, kinds: [], text: hit.file.name, sent: hit.sent)
            case .message, .file, .conversation, .person:
                return nil
            }
        }
        guard replacing || !records.isEmpty else { return }
        // Register the read before suspending so a change arriving during it
        // still invalidates that record for the next pass.
        for record in records { storedItemTexts[record.event] = record.text }
        var seen: Set<EventId> = []
        let read = records.isEmpty ? [:] : await itemReader.items(of: records.filter { seen.insert($0.event).inserted })
        guard sequence == newest else { return }
        mutate(\.items) {
            if replacing { storedItems.removeAll() }
            for record in records {
                storedItems[record.event] = read[record.event]
                if read[record.event] == nil { storedItemTexts[record.event] = nil }
            }
        }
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
        await refreshIfReady()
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
        // Counts are local, while a selected People page also includes directory hits.
        // A delayed count must never claim fewer results than the page already shows.
        if let count = counts[request.kind] {
            switch count {
            case .exact(let total): return .exact(max(total, items.count))
            case .atLeast(let total): return .atLeast(max(total, items.count))
            }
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
            request: request, searched: searched, page: next, items: items + next.items, counts: counts, correction: correction,
            loadingMore: false, olderMention: olderMention || next.olderMention)
    }

    /// The same results offering `correction`.
    func correcting(_ correction: SearchPageCorrection) -> SearchPageShown {
        details(counts: counts, correction: correction)
    }

    func details(counts: [SearchResultKind: SearchCount], correction: SearchPageCorrection?) -> SearchPageShown {
        SearchPageShown(
            request: request, searched: searched, page: page, items: items, counts: counts, correction: correction,
            loadingMore: loadingMore, olderMention: olderMention)
    }
}
