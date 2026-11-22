import FabricCore
import FabricSearch
import FabricStore
import FabricTestScratchTesting
import Synchronization
import Testing

/// The gate between today's engine and the search file (`docs/research/search-spec-proposal.md#the-search-engine-contract`): the lead's conditions
/// of 2026-11-17 on what answers while the move runs, against today's real engine over a store and a stand-in of the
/// search file whose coverage the test turns. The fourth condition, that nothing in the window names an engine, is
/// `SearchSeamGuardTests`'.
@Suite(.scratchDirectory)
struct SearchGateTests {
    /// One list never mixes the engines: a list whose first page today's engine answered is continued by today's engine
    /// to its end, page after page, after its scope turned to the search file, with every hit once; the next search
    /// asks the file.
    @Test func oneListNeverMixesTheEngines() async throws {
        // Arrange
        let store = try await SearchSeamTests.storeOfSeventyHits()
        let maker = StandInFileEngine(covering: false)
        let search = MessageSearchEngines(choice: .searchFile, searchFile: maker).account(SearchSeamTests.parts(of: store))
        let pager = search.pager()

        // Act
        let pages = try await SeamRequests.everyPage("pricing", of: pager) { maker.search.turn(covering: true) }
        let afterTurn = try await pager.page(SeamRequests.first("pricing", sequence: 2))
        await store.close()

        // Assert
        let events = pages.flatMap(\.events)
        #expect(pages.map(\.engine) == [.blindIndex, .blindIndex, .blindIndex])
        #expect(events.count == 70)
        #expect(Set(events).count == 70)
        #expect(events.allSatisfy { !StandInFileSearch.firstEvents.contains($0) && !StandInFileSearch.secondEvents.contains($0) })
        guard case .page(let answer) = afterTurn else {
            Issue.record("the search after the turn was superseded")
            return
        }
        #expect(answer.answeredBy == .searchFile)
    }

    /// A list open when its scope turns does not change under the person: its pages after the turn are the pages the
    /// same list shows when nothing turns, the turn alone asks the search file for nothing, and only the next search
    /// does.
    @Test func anOpenListDoesNotChangeWhenItsScopeTurns() async throws {
        // Arrange
        let store = try await SearchSeamTests.storeOfSeventyHits()
        let turning = StandInFileEngine(covering: false)
        let still = StandInFileEngine(covering: false)
        let parts = SearchSeamTests.parts(of: store)
        let turned = MessageSearchEngines(choice: .searchFile, searchFile: turning).account(parts).pager()
        let control = MessageSearchEngines(choice: .searchFile, searchFile: still).account(parts).pager()

        // Act
        let withTurn = try await SeamRequests.everyPage("pricing", of: turned) { turning.search.turn(covering: true) }
        let pagesAskedOfTheFile = turning.search.pagesAnswered
        let withoutTurn = try await SeamRequests.everyPage("pricing", of: control)
        let nextSearch = try await turned.page(SeamRequests.first("pricing", sequence: 2))
        await store.close()

        // Assert
        #expect(withTurn.map(\.events) == withoutTurn.map(\.events))
        #expect(pagesAskedOfTheFile == 0)
        #expect(turning.search.pagesAnswered == 1)
        guard case .page(let answer) = nextSearch else {
            Issue.record("the next search was superseded")
            return
        }
        #expect(answer.hits.map(\.event) == StandInFileSearch.firstEvents)
    }

    /// Each answer carries the coverage of the engine that answered it, so the note above it is true of that engine:
    /// today's engine's answer has today's coverage and never "still preparing"; the file's answer has the file's.
    @Test func eachAnswerCarriesTheCoverageOfTheEngineThatAnsweredIt() async throws {
        // Arrange
        let store = try await SearchSeamTests.storeOfSeventyHits()
        let maker = StandInFileEngine(covering: false)
        let parts = SearchSeamTests.parts(of: store)
        let gate = MessageSearchEngines(choice: .searchFile, searchFile: maker).account(parts).pager()
        let todayAlone = MessageSearchEngines(choice: .blindIndex).account(parts).pager()

        // Act
        let before = try await gate.page(SeamRequests.first("pricing", sequence: 1))
        let todays = try await todayAlone.page(SeamRequests.first("pricing", sequence: 1))
        maker.search.turn(covering: true)
        let after = try await gate.page(SeamRequests.first("pricing", sequence: 2))
        await store.close()

        // Assert
        guard case .page(let fromToday) = before, case .page(let fromTodayAlone) = todays, case .page(let fromFile) = after else {
            Issue.record("a page was superseded")
            return
        }
        #expect(fromToday.answeredBy == .blindIndex)
        #expect(fromToday.sort == .newest)
        #expect(fromToday.coverage == fromTodayAlone.coverage)
        #expect(fromToday.coverage.preparing == nil)
        #expect(fromToday.coverage.searched == 2)
        #expect(fromFile.answeredBy == .searchFile)
        #expect(fromFile.coverage == StandInFileSearch.coverage)
    }

    /// The gate asks the file about the scope and the visibility of the query itself: a search inside one
    /// conversation, seen by a program that may see two, asks about that conversation as that program sees it.
    @Test func theGateAsksAboutTheQuerysOwnScopeAndVisibility() async throws {
        // Arrange
        let store = try await SearchSeamTests.storeOfSeventyHits()
        let maker = StandInFileEngine(covering: true)
        let room = TestIDs.room("seam-a")
        let visible = SearchVisibility.only([room, TestIDs.room("seam-b")])
        let pager = MessageSearchEngines(choice: .searchFile, searchFile: maker).account(SearchSeamTests.parts(of: store)).pager()

        // Act
        _ = try await pager.page(SeamRequests.first("pricing", scope: .rooms(SearchRooms(single: room)), visible: visible))
        await store.close()

        // Assert
        let questions = maker.search.questions
        #expect(questions.count == 1)
        #expect(questions.first?.0 == .rooms(SearchRooms(single: room)))
        #expect(questions.first?.1 == visible)
    }

    /// A newer query of a view supersedes an older one whichever engine answers each: the older query's answer from
    /// today's engine is withheld once the view's newer query started, although the file answered the newer one.
    @Test func aNewerQuerySupersedesAnOlderOneAcrossTheEngines() async throws {
        // Arrange
        let store = try await SearchSeamTests.storeOfSeventyHits()
        let maker = StandInFileEngine(covering: true)
        let pager = MessageSearchEngines(choice: .searchFile, searchFile: maker).account(SearchSeamTests.parts(of: store)).pager()

        // Act
        let newer = try await pager.page(SeamRequests.first("pricing", sequence: 5))
        maker.search.turn(covering: false)
        let older = try await pager.page(SeamRequests.first("pricing", sequence: 4))
        await store.close()

        // Assert
        guard case .page = newer, case .superseded = older else {
            Issue.record("an older query of the view was answered after a newer one started")
            return
        }
    }

    /// A query of a view still running in one engine when a newer query of the same view starts in the other is
    /// withheld when it answers: the newer query's answer is the view's, whichever engine finished last.
    @Test func anOlderQueryStillRunningIsWithheldWhenANewerOneStarts() async throws {
        // Arrange
        let store = try await SearchSeamTests.storeOfSeventyHits()
        let held = HeldFileSearch()
        let pager = MessageSearchEngines(choice: .searchFile, searchFile: HeldFileEngine(search: held)).account(SearchSeamTests.parts(of: store)).pager()

        // Act
        let older = Task { try await pager.page(SeamRequests.first("pricing", sequence: 4)) }
        await held.entered()
        held.turn(covering: false)
        let newer = try await pager.page(SeamRequests.first("pricing", sequence: 5))
        held.release()
        let olderOutcome = try await older.value
        await store.close()

        // Assert
        guard case .page(let answer) = newer, case .superseded = olderOutcome else {
            Issue.record("the older query's answer reached the view after a newer query started")
            return
        }
        #expect(answer.answeredBy == .blindIndex)
    }

    /// What the window and the tool may offer follows the engine that answers: nothing beyond newest first from today's
    /// engine, every sort, filter, count and correction once the file covers the scope; counts come from the engine a
    /// first page would come from, and corrections only once the file covers the whole account the asker may see.
    @Test func abilitiesCountsAndCorrectionsFollowTheAnsweringEngine() async throws {
        // Arrange
        let store = try await SearchSeamTests.storeOfSeventyHits()
        let maker = StandInFileEngine(covering: false)
        let search = MessageSearchEngines(choice: .searchFile, searchFile: maker).account(SearchSeamTests.parts(of: store))
        let request = SeamRequests.first("pricing")

        // Act
        let todaysAbilities = await search.abilities(.account, visible: .everything)
        let todaysCounts = try await search.pager().counts(request)
        let todaysCorrections = try await search.corrections(of: UserText("pricng"), visible: .everything)
        maker.search.turn(covering: true)
        let fileAbilities = await search.abilities(.account, visible: .everything)
        let fileCounts = try await search.pager().counts(request)
        let fileCorrections = try await search.corrections(of: UserText("pricng"), visible: .everything)
        await store.close()

        // Assert
        #expect(todaysAbilities == .todaysIndex)
        #expect(!todaysAbilities.contains(.relevance) && !todaysAbilities.contains(.from) && !todaysAbilities.contains(.counts))
        #expect(todaysCounts == nil)
        #expect(todaysCorrections == [])
        #expect(fileAbilities == .searchFile)
        #expect(fileAbilities.isSuperset(of: [.relevance, .oldest, .from, .inConversation, .with, .dates, .or, .counts, .corrections]))
        #expect(fileCounts == StandInFileSearch.counts)
        #expect(fileCorrections == [StandInFileSearch.correction])
    }

    /// The owner's report 11 of 2026-11-22 (the results page offered no filter but In): once the file answers at all,
    /// the window and the tool may offer everything it honours, before it covers the scope; a first page that asks for
    /// an order or a filter today's engine cannot honour goes to the file, with the file's coverage and counts; a plain
    /// newest-first page stays with today's engine until the file covers the scope.
    @Test func whatTodaysEngineCannotHonourGoesToTheFileOnceItAnswers() async throws {
        // Arrange
        let store = try await SearchSeamTests.storeOfSeventyHits()
        let maker = StandInFileEngine(covering: false, answering: true)
        let search = MessageSearchEngines(choice: .searchFile, searchFile: maker).account(SearchSeamTests.parts(of: store))
        let pager = search.pager()
        let plain = StructuredQuery(requirements: [QueryRequirement(anyOf: [QueryCondition(excluded: false, test: .term("pricing", beginning: false))])])
        let filtered = plain.adding([QueryRequirement(anyOf: [QueryCondition(excluded: false, test: .sender(SearchStore.alice))])])
        let newest = MessagePageRequest(typed: UserText("pricing"), query: plain, sort: .newest, scope: .account, visible: .everything, after: nil, sequence: 1)
        let relevant = MessagePageRequest(typed: UserText("pricing"), query: plain, sort: .relevance, scope: .account, visible: .everything, after: nil, sequence: 2)
        let fromAlice = MessagePageRequest(
            typed: UserText("pricing from:\(SearchStore.alice.rawValue)"), query: filtered, sort: .newest, scope: .account, visible: .everything, after: nil,
            sequence: 3)

        // Act
        let abilities = await search.abilities(.account, visible: .everything)
        let plainPage = try await pager.page(newest)
        let relevantPage = try await pager.page(relevant)
        let filteredPage = try await pager.page(fromAlice)
        let filteredCounts = try await pager.counts(fromAlice)
        let plainCounts = try await pager.counts(newest)
        await store.close()

        // Assert
        #expect(abilities == .searchFile)
        guard case .page(let fromToday) = plainPage, case .page(let byRelevance) = relevantPage, case .page(let bySender) = filteredPage else {
            Issue.record("a page was superseded")
            return
        }
        #expect(fromToday.answeredBy == .blindIndex)
        #expect(byRelevance.answeredBy == .searchFile)
        #expect(bySender.answeredBy == .searchFile)
        #expect(bySender.coverage == StandInFileSearch.coverage)
        #expect(filteredCounts == StandInFileSearch.counts)
        #expect(plainCounts == nil)
    }

    /// Mistake: a request routed to an engine that ignores part of it. Today's engine honours words, phrases and newest
    /// first only; the search file honours every order, filter, exclusion, beginning and `OR`.
    @Test func anEngineHonoursARequestOnlyWhenItHonoursEveryPartOfIt() throws {
        // Arrange
        let word = QueryCondition(excluded: false, test: .term("pricing", beginning: false))
        let request = { (sort: SearchSort, conditions: [[QueryCondition]]) in
            MessagePageRequest(
                typed: UserText("pricing"), query: StructuredQuery(requirements: conditions.map { QueryRequirement(anyOf: $0) }), sort: sort, scope: .account,
                visible: .everything, after: nil, sequence: 1)
        }
        let plain = request(.newest, [[word], [QueryCondition(excluded: false, test: .phrase("launch plan"))]])
        let asked = [
            request(.relevance, [[word]]), request(.oldest, [[word]]), request(.newest, [[word, QueryCondition(excluded: false, test: .term("cost", beginning: false))]]),
            request(.newest, [[QueryCondition(excluded: true, test: .term("draft", beginning: false))]]),
            request(.newest, [[QueryCondition(excluded: false, test: .term("pric", beginning: true))]]),
            request(.newest, [[word], [QueryCondition(excluded: false, test: .sender(SearchStore.alice))]]),
            request(.newest, [[word], [QueryCondition(excluded: false, test: .has(.link))]]),
            request(.newest, [[word], [QueryCondition(excluded: false, test: .has(.file))]]),
            request(.newest, [[word], [QueryCondition(excluded: false, test: .time(notBefore: 0, before: nil))]]),
            request(.newest, [[word], [QueryCondition(excluded: false, test: .inThread)]]),
            request(.newest, [[word], [QueryCondition(excluded: false, test: .mentions(SearchStore.alice))]]),
        ]

        // Act
        let todaysPlain = SearchAbilities.todaysIndex.honours(plain)
        let todaysAsked = asked.map { SearchAbilities.todaysIndex.honours($0) }
        let filesAsked = asked.map { SearchAbilities.searchFile.honours($0) }

        // Assert
        #expect(todaysPlain)
        #expect(todaysAsked == Array(repeating: false, count: asked.count))
        #expect(filesAsked == Array(repeating: true, count: asked.count))
    }

    /// Today's engine through the seam keeps a program's visibility inside its query: a page lists only the
    /// conversations the asker may see, a scope with none of them lists nothing, and a cursor of the search file is
    /// refused rather than continued by today's engine, even one whose token today's engine could read.
    @Test func todaysPagesKeepTheVisibilityAndRefuseTheFilesCursor() async throws {
        // Arrange
        let store = try await SearchSeamTests.storeOfSeventyHits()
        let pager = MessageSearchEngines(choice: .blindIndex).account(SearchSeamTests.parts(of: store)).pager()
        let seen = TestIDs.room("seam-b")
        guard case .page(let first) = try await pager.page(SeamRequests.first("pricing", sequence: 1)), let todays = first.next else {
            Issue.record("today's first page had no next page")
            return
        }
        let fileCursor = MessagePageCursor(engine: .searchFile, snapshot: todays.snapshot, token: todays.token)

        // Act
        let visibleOnly = try await SeamRequests.everyPage("pricing", of: SeamPager(pager, visible: .only([seen])))
        let nothingVisible = try await pager.page(
            SeamRequests.first("pricing", scope: .rooms(SearchRooms(single: TestIDs.room("seam-a"))), visible: .only([seen]), sequence: 2))
        let foreign: SearchFailure?
        do throws(SearchFailure) {
            _ = try await pager.page(SeamRequests.next("pricing", after: fileCursor, sequence: 3))
            foreign = nil
        } catch {
            foreign = error
        }
        await store.close()

        // Assert
        #expect(visibleOnly.flatMap(\.events).count == 35)
        #expect(visibleOnly.flatMap(\.events).allSatisfy { $0.rawValue.contains("s1m") })
        guard case .page(let empty) = nothingVisible, case .cursorExpired? = foreign else {
            Issue.record("a hidden scope was searched, or the file's cursor was continued")
            return
        }
        #expect(empty.hits.isEmpty)
    }
}

/// A pager whose every request is seen by `visible`.
struct SeamPager: MessageSearchPaging {
    /// The pager asked.
    let base: any MessageSearchPaging
    /// What the asker may see.
    let visible: SearchVisibility

    /// `base` seen by `visible`.
    init(_ base: any MessageSearchPaging, visible: SearchVisibility) {
        self.base = base
        self.visible = visible
    }

    /// The base's counts.
    func counts(_ request: MessagePageRequest) async throws(SearchFailure) -> MessagePageCounts? {
        try await base.counts(request)
    }

    /// The request with this visibility.
    func page(_ request: MessagePageRequest) async throws(SearchFailure) -> MessagePageOutcome {
        try await base.page(
            MessagePageRequest(
                typed: request.typed, query: request.query, sort: request.sort, scope: request.scope, visible: visible, after: request.after,
                pageSize: request.pageSize, sequence: request.sequence))
    }
}

/// A search file engine handing out `HeldFileSearch`.
struct HeldFileEngine: SearchFileEngineMaking {
    /// The held search.
    let search: HeldFileSearch

    /// The held search.
    func account(_ parts: AccountSearchParts) -> any SearchFileSearch { search }
}

/// A search file whose pages wait for the test: each page says it has started, then waits until `release()`, then
/// answers as `StandInFileSearch` does.
final class HeldFileSearch: SearchFileSearch, MessageSearchPaging {
    /// Whether every scope is covered.
    private let covering = Mutex(true)
    /// Opens when a page has started.
    private let started = AsyncStream<Void>.makeStream()
    /// Opens when the test releases the page.
    private let released = AsyncStream<Void>.makeStream()
    /// The answers once released.
    private let answers = StandInFileSearch(covering: true)

    /// Covering every scope.
    init() {}

    /// Turns the coverage.
    func turn(covering: Bool) {
        self.covering.withLock { $0 = covering }
    }

    /// Returns once a page has started.
    func entered() async {
        for await _ in started.stream {
            return
        }
    }

    /// Lets the waiting page answer.
    func release() {
        released.continuation.finish()
    }

    /// Whatever the switch says.
    func covers(_ scope: SearchScope, visible: SearchVisibility) async -> Bool {
        covering.withLock { $0 }
    }

    /// Itself.
    func pager() -> any MessageSearchPaging { self }

    /// None.
    func corrections(of typed: UserText, visible: SearchVisibility) async throws(SearchFailure) -> [SearchSuggestedWord] { [] }

    /// None.
    func counts(_ request: MessagePageRequest) async throws(SearchFailure) -> MessagePageCounts? { nil }

    /// Says it started, waits for the release, then answers.
    func page(_ request: MessagePageRequest) async throws(SearchFailure) -> MessagePageOutcome {
        started.continuation.yield()
        for await _ in released.stream {}
        return try await answers.pager().page(request)
    }
}
