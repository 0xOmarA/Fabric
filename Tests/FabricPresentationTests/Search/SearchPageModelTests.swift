import FabricCore
import FabricPresentation
import FabricSearch
import FabricTestSearch
import Foundation
import Synchronization
import Testing

/// The results page's model over the stand-in source (DESIGN.md 3.6.3; spec Q9, S13, S14, S16, R2, T4, T5, S7): the
/// text is the query, the row's edits write their clauses, the sorts list the same messages, typing mistakes are
/// corrected. Each test names the mistake it fails on.
@MainActor
@Suite
struct SearchPageModelTests {
    @Test func changesWhileTheFirstPageIsBeingReadCauseOneCatchUpRead() async throws {
        let today = Date(timeIntervalSince1970: 1_790_000_000)
        let corpus = try SearchPageFixture.company(today: today, calendar: .current)
        let reading = WakeSignal()
        let release = WakeSignal()
        let started = reading.generation
        let held = release.generation
        let source = ChangingSorts(corpus, honoured: SearchPageSort.allCases)
        source.holdFirstRead {
            reading.notify()
            await release.wait(since: held)
            return SearchResultsPage(items: [])
        }
        let page = SearchPageModel(source: source, today: { today })
        page.search("pricing")
        await reading.wait(since: started)

        page.noteIndexChange()
        await page.refreshIfReady()
        page.noteIndexChange()
        await page.refreshIfReady()
        release.notify()
        await page.settled()

        #expect(!Self.results(page).isEmpty)
        #expect(source.pageReads == 2)
    }

    @Test func aPageShowsWhileCountsAreStillWaiting() async throws {
        let today = Date(timeIntervalSince1970: 1_790_000_000)
        let corpus = try SearchPageFixture.company(today: today, calendar: .current)
        let counting = WakeSignal()
        let release = WakeSignal()
        let started = counting.generation
        let held = release.generation
        let source = ChangingSorts(corpus, honoured: SearchPageSort.allCases) {
            counting.notify()
            await release.wait(since: held)
        }
        let page = SearchPageModel(source: source, today: { today })

        page.search("pricing")
        await counting.wait(since: started)
        let displayed = Self.shown(page)
        release.notify()
        await page.settled()

        #expect(displayed?.items.isEmpty == false)
        #expect(displayed?.counts.isEmpty == true)
        #expect(Self.shown(page)?.counts.isEmpty == false)
    }

    /// Mistake: a toggle that changes the list without writing its clause into the field, or writes it without
    /// searching again. "Has a Link" writes `has:link`, tells the field, and every listed message holds a link.
    @Test func aToggleWritesItsClauseTellsTheFieldAndNarrows() async throws {
        let page = try Self.page()
        var told: [String] = []
        page.textChanged = { told.append($0) }
        try await Self.search("pricing", on: page)
        let before = Self.events(page)

        page.toggle(.hasLink)
        await Self.untilShown(page, text: "pricing has:link")

        #expect(page.text.text == "pricing has:link")
        #expect(told == ["pricing has:link"])
        #expect(page.isOn(.hasLink))
        let after = Self.results(page)
        #expect(!after.isEmpty && after.count < before.count)
        #expect(after.allSatisfy { $0.record.kinds.contains(.link) })
    }

    /// Mistake: the row keeping a filter state of its own. The same filter chosen in the row and typed in the field
    /// lists the same messages in the same order, card for card (Q9, S14).
    @Test func aFilterChosenInTheRowAndTypedInTheFieldListTheSame() async throws {
        let chosen = try Self.page()
        let typed = try Self.page()
        try await Self.search("pricing", on: chosen)

        chosen.check(.from, "@sara:example.org", on: true)
        await Self.untilShown(chosen, text: "pricing from:@sara:example.org")
        try await Self.search("pricing from:@sara:example.org", on: typed)

        #expect(!Self.events(chosen).isEmpty)
        #expect(Self.events(chosen) == Self.events(typed))
        #expect(chosen.text.values(of: .from) == ["@sara:example.org"])
        #expect(typed.text.values(of: .from) == ["@sara:example.org"])
    }

    /// Mistake: Clear Filters dropping the words, or leaving a clause behind.
    @Test func clearFiltersRemovesEveryClauseAndKeepsTheWords() async throws {
        let page = try Self.page()
        try await Self.search("annual  pricing from:@sara:example.org -in:#sales:example.org has:link", on: page)

        page.clearFilters()
        await Self.untilShown(page, text: "annual  pricing")

        #expect(page.text.text == "annual  pricing")
        #expect(!page.text.hasFilters)
    }

    /// Mistake: a sort that changes which messages are listed (R2), or Newest and Oldest not in time order.
    @Test func theThreeSortsListTheSameMessages() async throws {
        let page = try Self.page()
        try await Self.search("pricing", on: page)
        let relevant = Self.results(page)

        page.choose(SearchPageSort.newest)
        await untilObserved { if case .shown(let shown) = page.state { shown.request.sort == .newest } else { false } }
        let newest = Self.results(page)
        page.choose(SearchPageSort.oldest)
        await untilObserved { if case .shown(let shown) = page.state { shown.request.sort == .oldest } else { false } }
        let oldest = Self.results(page)

        #expect(relevant.count > 3)
        #expect(Set(relevant.map(\.record.event)) == Set(newest.map(\.record.event)))
        #expect(Set(relevant.map(\.record.event)) == Set(oldest.map(\.record.event)))
        #expect(newest.map(\.record.sent) == newest.map(\.record.sent).sorted(by: >))
        #expect(oldest.map(\.record.sent) == oldest.map(\.record.sent).sorted())
        #expect(relevant.map(\.record.event) != newest.map(\.record.event))
    }

    /// Mistake: "Last 7 Days" counting seven days back without leaving out the day `after:` names (O2), or counting in
    /// another time zone.
    @Test func lastSevenDaysWritesTheDayBeforeTheSeventhDayBack() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "Asia/Riyadh"))
        let lateEvening = try #require(calendar.date(from: DateComponents(year: 2026, month: 11, day: 16, hour: 23, minute: 30)))

        let value = SearchPageModel.lastSevenDays(from: lateEvening, calendar: calendar)

        #expect(value == "2026-11-09")
    }

    /// Mistake: a toggle chosen twice writing its clause twice, or not switching off.
    @Test func aToggleSwitchesOffAndLastSevenDaysReplacesAnEarlierAfter() async throws {
        let page = try Self.page()
        try await Self.search("pricing after:2026-01-01", on: page)

        page.toggle(.lastSevenDays)
        await Self.untilShown(page, text: "pricing after:2026-11-09")
        page.toggle(.lastSevenDays)
        await Self.untilShown(page, text: "pricing")

        #expect(page.text.text == "pricing")
    }

    /// Mistake: the kind chooser's counts not being the source's, or a kind's results listed under another kind.
    @Test func eachKindListsItsOwnResultsWithItsCount() async throws {
        let page = try Self.page()
        try await Self.search("pricing", on: page)

        let counts = Self.shown(page)?.counts ?? [:]
        let messages = Self.results(page).count
        page.choose(SearchResultKind.files)
        await untilObserved { if case .shown(let shown) = page.state { shown.request.kind == .files } else { false } }
        let files = Self.shown(page)?.items ?? []

        #expect(counts[.messages] == .exact(messages))
        #expect(counts[.files] == .exact(files.count))
        #expect(!files.isEmpty)
        #expect(files.allSatisfy { if case .file = $0 { true } else { false } })
        #expect(counts[.people] == .exact(0))
    }

    /// Mistake: a query with nothing found as typed showing "Nothing turned up" while its correction finds messages
    /// (T4).
    @Test func nothingFoundAsTypedShowsTheCorrectedResults() async throws {
        let page = try Self.page()

        try await Self.search("pricng", on: page)

        let shown = try #require(Self.shown(page))
        #expect(shown.correction == .showingInstead(corrected: "pricing", typed: "pricng"))
        #expect(shown.searched.text == "pricing")
        #expect(!shown.items.isEmpty)
        #expect(page.text.text == "pricng")
    }

    /// Mistake: "Search for “pricng” instead" correcting the words again, so the person can never search what they
    /// typed (T9).
    @Test func wordsChosenAsTypedAreNotCorrectedAgain() async throws {
        let page = try Self.page()
        try await Self.search("pricng", on: page)

        page.searchInstead("pricng", asTyped: true)
        await untilObserved { if case .shown(let shown) = page.state { shown.correction == nil } else { false } }

        let shown = try #require(Self.shown(page))
        #expect(shown.searched.text == "pricng")
        #expect(shown.items.isEmpty)
        #expect(page.text.text == "pricng")
    }

    /// Mistake: a careful query corrected (T8: a filter or a quoted phrase anywhere in it), or a word's beginning sent
    /// to the word list (T1).
    @Test func carefulQueriesAndBeginningsAreNeverCorrected() async throws {
        let queries = ["pricng in:#product:example.org", "\"pricng notes\"", "pricng \"notes\"", "pricng*"]

        var corrections: [SearchPageCorrection?] = []
        for query in queries {
            let page = try Self.page()
            try await Self.search(query, on: page)
            corrections.append(Self.shown(page)?.correction)
        }

        #expect(corrections == [nil, nil, nil, nil])
    }

    /// Mistake: "Did you mean …?" naming one corrected word picked at random instead of what its link runs (T5); the
    /// same query asked five times reads the same.
    @Test func didYouMeanNamesTheCorrectedQueryEveryTime() async throws {
        var lines: [SearchPageCorrection?] = []

        for _ in 0..<5 {
            let page = try Self.page()
            try await Self.search("rolout pricnig", on: page)
            lines.append(Self.shown(page)?.correction)
        }

        #expect(lines == Array(repeating: .didYouMean(word: "rollout pricing", suggested: "rollout pricing"), count: 5))
    }

    /// Mistake: Return in the field correcting again the words the person chose to search as typed (T9).
    @Test func returnKeepsTheWordsChosenAsTyped() async throws {
        let page = try Self.page()
        try await Self.search("pricng", on: page)
        page.searchInstead("pricng", asTyped: true)
        await untilObserved { if case .shown(let shown) = page.state { shown.correction == nil } else { false } }

        page.search("pricng")
        await untilObserved { if case .shown = page.state { true } else { false } }

        #expect(Self.shown(page)?.correction == nil)
        #expect(Self.shown(page)?.searched.text == "pricng")
    }

    /// Mistake: names on People and Conversations corrected with the messages' word list (T2, T7).
    @Test func namesAreNotCorrectedWithTheMessagesWordList() async throws {
        let page = try Self.page()
        page.choose(SearchResultKind.people)

        try await Self.search("jonha", on: page)

        #expect(Self.shown(page)?.correction == nil)
        #expect(Self.shown(page)?.searched.text == "jonha")
    }

    /// Mistake: a few results hiding a correction that finds three times as many (T5).
    @Test func fewFoundOffersDidYouMean() async throws {
        let page = try Self.page()

        try await Self.search("lanch", on: page)

        let shown = try #require(Self.shown(page))
        #expect(shown.items.count == 1)
        #expect(shown.correction == .didYouMean(word: "launch", suggested: "launch"))
    }

    /// Mistake: a person filter that names nobody dropped silently, listing every match (S7, Q6).
    @Test func aFilterNamingNobodyListsNothingAndSaysWhich() async throws {
        let page = try Self.page()

        try await Self.search("pricing from:@avva", on: page)

        let shown = try #require(Self.shown(page))
        #expect(shown.items.isEmpty)
        #expect(shown.page.unresolved.map(\.modifier) == [.from])
        #expect(shown.page.unresolved.map(\.value) == ["@avva"])
    }

    @Test func filterEditsPreserveUnrelatedWordsAndAlternatives() {
        let mixed = SearchFilterText("urgent OR has:link  résumé in:studio OR in:design")
        #expect(mixed.clearingFilters().text == "urgent  résumé")
        #expect(mixed.removing(.in, "studio").text == "urgent OR has:link  résumé in:design")
        #expect(SearchFilterText("a OR has:link OR b").clearingFilters().text == "a OR b")
        #expect(SearchFilterText("has:link OR in:general").clearingFilters().text.isEmpty)
        #expect(SearchFilterText(#"from:"S Chen"plan"#).replacingValue(.from, "S Chen", with: "@sara").text == "from:@sara plan")
        #expect(SearchFilterText("a OR").adding(.has, "link").text == "a has:link OR")
        #expect(SearchFilterText(#"x "a plan"#).adding(.has, "link").text == #"x has:link "a plan"#)
    }

    /// Mistake: the seam reading clauses its own way instead of through the parser: a quoted value, an excluded
    /// filter and a phrase with a colon inside.
    @Test func theTextIsReadByTheParsersClauses() {
        let typed = "plan in:\"Design review\" -has:link \"from:alice\" from:@sara:example.org"

        let text = SearchFilterText(typed)

        #expect(text.values(of: .in) == ["Design review"])
        #expect(text.values(of: .has).isEmpty)
        #expect(text.values(of: .from) == ["@sara:example.org"])
        #expect(text.words == ["plan"])
        #expect(text.removing(.from, "@sara:example.org").text == "plan in:\"Design review\" -has:link \"from:alice\"")
        #expect(text.adding(.in, "Launch notes").values(of: .in) == ["Design review", "Launch notes"])
    }

    /// OWNER 2026-11-18, item 3. Mistake: a sort offered that the engine answering cannot honour, or asked for anyway.
    /// An engine that only orders by time offers Newest alone, and every search runs Newest.
    @Test func onlyTheSortsTheSourceHonoursAreOffered() async throws {
        let page = try Self.page(sorts: [.newest])

        page.search("pricing")
        await untilObserved { if case .shown(let shown) = page.state { page.sorts == [.newest] && shown.request.sort == .newest } else { false } }
        page.choose(SearchPageSort.relevance)

        #expect(page.sorts == [.newest])
        #expect(page.sort == .newest)
        #expect(Self.shown(page)?.request.sort == .newest)
    }

    /// Mistake: the honoured orders read once per page (Search S's finding of 2026-11-18): when the engine answering
    /// changes in a session (today's engine, Newest only, then the search file, all three), the menu follows at the next
    /// search.
    @Test func theOfferedSortsFollowTheEngineAnsweringAtEachSearch() async throws {
        let calendar = Self.calendar
        let today = try #require(calendar.date(from: DateComponents(year: 2026, month: 11, day: 16, hour: 12)))
        let corpus = try SearchPageFixture.company(today: today, calendar: calendar)
        let source = ChangingSorts(corpus, honoured: [.newest])
        let page = SearchPageModel(source: source, today: { today }, calendar: calendar)
        page.search("pricing")
        await untilObserved { if case .shown = page.state { page.sorts == [.newest] } else { false } }

        source.honour(SearchPageSort.allCases)
        page.search("launch")
        await untilObserved { if case .shown(let shown) = page.state { shown.request.text == "launch" && page.sorts.count == 3 } else { false } }

        #expect(page.sorts == SearchPageSort.allCases)
        page.choose(SearchPageSort.relevance)
        #expect(page.sort == .relevance)
    }

    /// The lead's rule of 2026-11-18 20:45. Mistake: the honoured filters read once per page model (the engine answering
    /// changes when the switch turns), or a toggle the engine does not honour switched on anyway; one typed in the
    /// text still switches off.
    @Test func theOfferedFiltersFollowTheEngineAnsweringAtEachSearch() async throws {
        let calendar = Self.calendar
        let today = try #require(calendar.date(from: DateComponents(year: 2026, month: 11, day: 16, hour: 12)))
        let corpus = try SearchPageFixture.company(today: today, calendar: calendar)
        let source = ChangingSorts(corpus, honoured: SearchPageSort.allCases)
        let nothing = SearchHonouredFilters(toggles: [], facets: [])
        source.honour(filters: nothing)
        let page = SearchPageModel(source: source, today: { today }, calendar: calendar)
        page.search("pricing has:link")
        await untilObserved { if case .shown = page.state { page.filters == nothing } else { false } }
        page.toggle(.inThread)
        let refused = page.text.text
        page.toggle(.hasLink)
        let typedOff = page.text.text

        source.honour(filters: .every)
        page.search("launch")
        await untilObserved { if case .shown(let shown) = page.state { shown.request.text == "launch" && page.filters == .every } else { false } }
        page.toggle(.inThread)

        #expect(refused == "pricing has:link")
        #expect(typedOff == "pricing")
        #expect(page.text.text == "launch is:thread")
    }

    /// DESIGN.md 3.6.8.3 item 5, More's Date. Mistake: a Date choice written beside another date clause (an `after:`
    /// kept under Today), Any Time leaving a date, Last 30 Days or This Year writing the wrong day, or the chosen choice
    /// not read back from the text.
    @Test func moreDateChoicesReplaceEveryDateClause() async throws {
        let page = try Self.page()
        try await Self.search("pricing after:2026-11-01", on: page)

        page.choose(SearchDatePreset.today)
        let today = (page.text.text, page.datePreset)
        page.choose(SearchDatePreset.last30Days)
        let lastThirty = (page.text.text, page.datePreset)
        page.choose(SearchDatePreset.thisYear)
        let year = (page.text.text, page.datePreset)
        page.choose(SearchDatePreset.anyTime)
        let anyTime = (page.text.text, page.datePreset)

        #expect(today.0 == "pricing on:today")
        #expect(today.1 == .today)
        #expect(lastThirty.0 == "pricing after:2026-10-17")
        #expect(lastThirty.1 == .last30Days)
        #expect(year.0 == "pricing during:2026")
        #expect(year.1 == .thisYear)
        #expect(anyTime.0 == "pricing")
        #expect(anyTime.1 == .anyTime)
    }

    /// C-197, More › Date › Custom Range…. Mistake: a range leaving out its first or last day (`after:` or `before:`
    /// naming the chosen days themselves), one day written as two clauses, a range written beside an earlier date
    /// clause, days given the wrong way round searched as nothing, or the range not read back (Custom Range… unchecked,
    /// its sheet starting elsewhere) while a typed day or Any Time reads as a range.
    @Test func aCustomRangeSearchesItsFirstAndLastDay() async throws {
        let page = try Self.page()
        try await Self.search("pricing on:today", on: page)
        let calendar = page.calendar
        let day = { (day: Int) in calendar.date(from: DateComponents(year: 2026, month: 11, day: day, hour: 15)) ?? .distantPast }
        let start = { (day: Int) in calendar.startOfDay(for: calendar.date(from: DateComponents(year: 2026, month: 11, day: day)) ?? .distantPast) }

        let typed = page.customRange
        page.choose(from: day(3), through: day(9))
        let range = (page.text.text, page.customRange, page.datePreset)
        page.choose(from: day(12), through: day(12))
        let one = (page.text.text, page.customRange)
        page.choose(from: day(9), through: day(3))
        let swapped = page.text.text
        page.choose(SearchDatePreset.last30Days)
        let preset = page.customRange
        page.choose(SearchDatePreset.anyTime)
        let none = page.customRange

        #expect(typed == nil)
        #expect(range.0 == "pricing after:2026-11-02 before:2026-11-10")
        #expect(range.1 == start(3)...start(9))
        #expect(range.2 == nil)
        #expect(one.0 == "pricing on:2026-11-12")
        #expect(one.1 == start(12)...start(12))
        #expect(swapped == "pricing after:2026-11-02 before:2026-11-10")
        #expect(preset == nil)
        #expect(none == nil)
    }

    /// OWNER 2026-11-18, item 4 (row H20: Return on a name never written to said "Nothing turned up" while the panel
    /// offered the person). Mistake: a search that finds no message but finds people left on an empty Messages page; the
    /// next search kept on People; or the page turning away from a kind the person chose.
    @Test func aSearchFindingOnlyPeopleListsPeople() async throws {
        let page = try Self.page()

        try await Self.search("priya", on: page)
        await page.settled()
        let turned = (page.kind, Self.shown(page).map { Self.people(in: $0) } ?? [])
        try await Self.search("pricing", on: page)
        await page.settled()
        let back = page.kind
        page.choose(SearchResultKind.messages)
        try await Self.search("priya", on: page)
        await page.settled()
        let chosen = (page.kind, Self.shown(page)?.items.count)

        #expect(turned.0 == .people)
        #expect(turned.1 == [try UserId("@priya:example.org")])
        #expect(back == .messages)
        #expect(chosen.0 == .messages)
        #expect(chosen.1 == 0)
    }

    /// The people a shown page lists.
    static func people(in shown: SearchPageShown) -> [UserId] {
        shown.items.compactMap { item in if case .person(let hit) = item { hit.user } else { nil } }
    }

    /// OWNER 2026-11-18, item 3. Mistake: the chosen sort forgotten at the next search (it is kept for the session).
    @Test func theChosenSortLastsForTheSession() async throws {
        let page = try Self.page()
        try await Self.search("pricing", on: page)
        page.choose(SearchPageSort.oldest)
        await untilObserved { if case .shown(let shown) = page.state { shown.request.sort == .oldest } else { false } }

        try await Self.search("launch", on: page)

        #expect(Self.shown(page)?.request.sort == .oldest)
        #expect(page.sort == .oldest)
    }

    /// OWNER 2026-11-18, item 4. Mistake: People listing only those the person has written to. Someone on the server
    /// with no conversation with the person is found by name.
    @Test func aPersonNeverWrittenToIsFoundUnderPeople() async throws {
        let page = try Self.page()
        page.choose(SearchResultKind.people)

        try await Self.search("priya", on: page)

        let people = (Self.shown(page)?.items ?? []).compactMap { if case .person(let person) = $0 { person.name } else { nil } }
        #expect(people == ["Priya Shah"])
    }

    // MARK: Support

    /// A page over the stand-in's company, dated 2026-11-16 at noon in UTC, its source honouring `sorts`.
    static func page(sorts: [SearchPageSort] = SearchPageSort.allCases) throws -> SearchPageModel {
        let calendar = Self.calendar
        let today = try #require(calendar.date(from: DateComponents(year: 2026, month: 11, day: 16, hour: 12)))
        let corpus = try SearchPageFixture.company(today: today, calendar: calendar, sorts: sorts)
        return SearchPageModel(source: corpus, today: { today }, calendar: calendar)
    }

    /// UTC.
    static var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        return calendar
    }

    /// Searches `text` on `page` and waits for its page.
    static func search(_ text: String, on page: SearchPageModel) async throws {
        page.search(text)
        await untilShown(page, text: text)
    }

    /// Waits for the page of `text`.
    static func untilShown(_ page: SearchPageModel, text: String) async {
        await untilObserved { if case .shown(let shown) = page.state { shown.request.text == text } else { false } }
    }

    /// The shown page.
    static func shown(_ page: SearchPageModel) -> SearchPageShown? {
        if case .shown(let shown) = page.state { shown } else { nil }
    }

    /// The shown message hits.
    static func results(_ page: SearchPageModel) -> [SearchMessageResult] {
        (shown(page)?.items ?? []).compactMap { if case .message(let hit) = $0 { hit } else { nil } }
    }

    /// The shown messages' events.
    static func events(_ page: SearchPageModel) -> [EventId] {
        results(page).map(\.record.event)
    }
}

/// A source whose engine honours different orders over time, as the switch to the search file does in a session.
final class ChangingSorts: SearchResultsSource {
    private let readCount = Mutex(0)
    private let firstRead = Mutex<(@Sendable () async -> SearchResultsPage)?>(nil)

    var pageReads: Int { readCount.withLock { $0 } }

    func holdFirstRead(_ work: @escaping @Sendable () async -> SearchResultsPage) {
        firstRead.withLock { $0 = work }
    }

    /// The source answering.
    private let inner: SearchPageFixture
    /// The orders honoured now.
    private let honoured: Mutex<[SearchPageSort]>
    /// The toggles and popovers honoured now.
    private let honouredFilters = Mutex(SearchHonouredFilters.every)
    private let beforeCounts: @Sendable () async -> Void

    /// `inner`, honouring `honoured` until told otherwise.
    init(_ inner: SearchPageFixture, honoured: [SearchPageSort], beforeCounts: @escaping @Sendable () async -> Void = {}) {
        self.inner = inner
        self.honoured = Mutex(honoured)
        self.beforeCounts = beforeCounts
    }

    /// The engine answering now honours `sorts`.
    func honour(_ sorts: [SearchPageSort]) {
        honoured.withLock { $0 = sorts }
    }

    /// The engine answering now honours `filters`.
    func honour(filters: SearchHonouredFilters) {
        honouredFilters.withLock { $0 = filters }
    }

    /// The toggles and popovers honoured now.
    func filters() async -> SearchHonouredFilters {
        honouredFilters.withLock { $0 }
    }

    /// The inner source's page.
    func page(_ request: SearchPageRequest) async throws(SearchPageFailure) -> SearchResultsPage {
        let first = readCount.withLock { count in
            count += 1
            return count == 1
        }
        if first, let work = firstRead.withLock({ $0 }) { return await work() }
        return try await inner.page(request)
    }

    /// The inner source's counts.
    func counts(_ request: SearchPageRequest) async throws(SearchPageFailure) -> [SearchResultKind: SearchCount] {
        await beforeCounts()
        return try await inner.counts(request)
    }

    /// The inner source's corrections.
    func corrections(of term: String) async -> [String] {
        await inner.corrections(of: term)
    }

    /// The inner source's values.
    func values(of facet: SearchFilterFacet, typed: String, for request: SearchPageRequest) async -> [SearchFacetValue] {
        await inner.values(of: facet, typed: typed, for: request)
    }

    /// The orders honoured now.
    func sorts() async -> [SearchPageSort] {
        honoured.withLock { $0 }
    }
}
