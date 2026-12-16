import FabricCore
import FabricSearch
import FabricStore
import FabricTestScratchTesting
import Synchronization
import Testing

/// The seam of message search (`docs/research/search-spec-proposal.md#the-search-engine-contract`): the switch's values, which engine an
/// account's message search answers with under each choice, and today's engine answering through the seam exactly as
/// its session does.
@Suite(.scratchDirectory)
struct SearchSeamTests {
    /// Production chooses the search file.
    @Test func productionShipsTheSearchFile() {
        let expected = SearchEngineChoice.searchFile

        let shipped = SearchEngineChoice.shipped

        #expect(shipped == expected)
    }

    /// A request's page size is kept within what an engine answers, 1 to 50: a program asking for none gets one, one
    /// asking for a thousand gets fifty.
    @Test func pageSizesAreBroughtWithinOneToFifty() {
        let asked = [0, 1, 30, 50, 1_000]

        let sizes = asked.map {
            MessagePageRequest(
                typed: UserText("pricing"), query: StructuredQuery(requirements: []), sort: .newest, scope: .account, visible: .everything, after: nil,
                pageSize: $0, sequence: 1
            ).pageSize
        }

        #expect(sizes == [1, 1, 30, 50, 50])
    }

    /// A suite's value names its engine exactly; nothing else names one, so an unset or misspelt value leaves the
    /// shipped engine.
    @Test func suiteValuesNameTheirEngineAndNothingElseDoes() {
        let names: [String?] = ["search-file", "blind-index"]
        let others: [String?] = [nil, "", "Search-File", "searchFile", "search-file "]

        let named = names.map { SearchEngineChoice(suiteValue: $0) }
        let unnamed = others.map { SearchEngineChoice(suiteValue: $0) }

        #expect(named == [.searchFile, .blindIndex])
        #expect(unnamed.allSatisfy { $0 == nil })
    }

    /// Today's engine through the seam lists every hit of a query, page after page, exactly as a session over the same
    /// store does, and says it is today's engine that answers.
    @Test func todaysEngineAnswersThroughTheSeamPageForPageAsItsSession() async throws {
        let store = try await Self.storeOfSeventyHits()
        let search = MessageSearchEngines(choice: .blindIndex).account(Self.parts(of: store))

        let answering = await search.answering
        let throughSeam = try await Self.everyPage("pricing", of: search.view())
        let direct = try await Self.everyPage("pricing", of: SearchSession(readers: store.readers, damage: RecordingDamage()))
        await store.close()

        #expect(answering == .blindIndex)
        #expect(throughSeam.count == 3)
        #expect(throughSeam.flatMap(\.self).count == 70)
        #expect(throughSeam == direct)
    }

    /// Each view of an account's message search keeps its own sequence (P4, DC 14.5): a newer query in one view never
    /// supersedes the query of another.
    @Test func eachViewKeepsItsOwnSequence() async throws {
        let store = try await Self.storeOfSeventyHits()
        let search = MessageSearchEngines(choice: .blindIndex).account(Self.parts(of: store))
        let field = search.view()
        let conversation = search.view()

        let newer = try await field.firstPage(SearchQuery(text: UserText("pricing"), scope: .account, sequence: 9))
        let other = try await conversation.firstPage(SearchQuery(text: UserText("pricing"), scope: .account, sequence: 1))
        await store.close()

        guard case .page = newer, case .page(let page) = other else {
            Issue.record("one view's query superseded another view's")
            return
        }
        #expect(page.hits.count == SearchSession.pageSize)
    }

    /// The search file chosen in a process that links no engine for it answers with today's engine, and says so,
    /// so nothing claims the new engine answered.
    @Test func searchFileWithoutItsEngineAnswersWithTodaysAndSaysSo() async throws {
        let store = try await Self.storeOfSeventyHits()
        let search = MessageSearchEngines(choice: .searchFile).account(Self.parts(of: store))

        let answering = await search.answering
        let pages = try await Self.everyPage("pricing", of: search.view())
        await store.close()

        #expect(answering == .blindIndex)
        #expect(pages.flatMap(\.self).count == 70)
    }

    /// A test sets the switch: with the search file chosen and its engine given, the account's message search asks
    /// that engine, built once from the account's own parts, and a first page of a scope it covers is its answer.
    @Test func aTestChoosesTheSearchFileEngine() async throws {
        let store = try await SearchStore.make()
        let maker = StandInFileEngine(covering: true)
        let parts = Self.parts(of: store)

        let search = MessageSearchEngines(choice: .searchFile, searchFile: maker).account(parts)
        let answering = await search.answering
        let outcome = try await search.pager().page(SeamRequests.first("pricing"))
        await store.close()

        #expect(answering == .searchFile)
        #expect(maker.accounts == [parts.account])
        guard case .page(let answer) = outcome else {
            Issue.record("the first page was superseded")
            return
        }
        #expect(answer.answeredBy == .searchFile)
        #expect(answer.hits.map(\.event) == StandInFileSearch.firstEvents)
    }

    /// Today's engine chosen never builds the search file's engine, even where the process links it.
    @Test func todaysChoiceNeverBuildsTheSearchFileEngine() async throws {
        let store = try await Self.storeOfSeventyHits()
        let maker = StandInFileEngine(covering: true)

        let search = MessageSearchEngines(choice: .blindIndex, searchFile: maker).account(Self.parts(of: store))
        let answering = await search.answering
        let pages = try await Self.everyPage("pricing", of: search.view())
        await store.close()

        #expect(answering == .blindIndex)
        #expect(maker.accounts.isEmpty)
        #expect(pages.flatMap(\.self).count == 70)
    }

    /// A store of 70 messages holding "pricing" in two conversations, indexed: three pages of 30.
    static func storeOfSeventyHits() async throws -> SearchStore {
        let store = try await SearchStore.make()
        for (index, room) in [TestIDs.room("seam-a"), TestIDs.room("seam-b")].enumerated() {
            let events = (0..<35).map { number in
                TestEvent.text("s\(index)m\(number)", "pricing note \(number)", at: Int64(1_000 * index + number))
            }
            try await store.store(events, in: room, perTransaction: 35)
        }
        _ = try await store.drain()
        return store
    }

    /// The parts of the store's account.
    static func parts(of store: SearchStore) -> AccountSearchParts {
        AccountSearchParts(account: store.location.account, user: SearchStore.alice, readers: store.readers, damage: RecordingDamage())
    }

    /// Every page of `text` over the account, each page's events in order.
    static func everyPage(_ text: String, of view: any MessageSearching) async throws -> [[EventId]] {
        let query = SearchQuery(text: UserText(text), scope: .account, sequence: 1)
        guard case .page(var page) = try await view.firstPage(query) else {
            throw SearchStoreError.superseded
        }
        var pages = [page.hits.map(\.event)]
        while case .more(let cursor) = page.continuation {
            guard case .page(let next) = try await view.nextPage(query, after: cursor) else {
                throw SearchStoreError.superseded
            }
            page = next
            pages.append(page.hits.map(\.event))
        }
        return pages
    }
}
