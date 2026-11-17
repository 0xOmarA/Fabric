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
    /// Production builds answer with today's engine until the lead turns the switch: the test fails when the default
    /// changes without this line changing with it.
    @Test func productionShipsTodaysEngine() {
        // Arrange
        let todays = SearchEngineChoice.blindIndex

        // Act
        let shipped = SearchEngineChoice.shipped

        // Assert
        #expect(shipped == todays)
    }

    /// A suite's value names its engine exactly; nothing else names one, so an unset or misspelt value leaves the
    /// shipped engine.
    @Test func suiteValuesNameTheirEngineAndNothingElseDoes() {
        // Arrange
        let names: [String?] = ["search-file", "blind-index"]
        let others: [String?] = [nil, "", "Search-File", "searchFile", "search-file "]

        // Act
        let named = names.map { SearchEngineChoice(suiteValue: $0) }
        let unnamed = others.map { SearchEngineChoice(suiteValue: $0) }

        // Assert
        #expect(named == [.searchFile, .blindIndex])
        #expect(unnamed.allSatisfy { $0 == nil })
    }

    /// Today's engine through the seam lists every hit of a query, page after page, exactly as a session over the same
    /// store does, and says it is today's engine that answers.
    @Test func todaysEngineAnswersThroughTheSeamPageForPageAsItsSession() async throws {
        // Arrange
        let store = try await Self.storeOfSeventyHits()
        let search = MessageSearchEngines(choice: .blindIndex).account(Self.parts(of: store))

        // Act
        let answering = await search.answering
        let throughSeam = try await Self.everyPage("pricing", of: search.view())
        let direct = try await Self.everyPage("pricing", of: SearchSession(readers: store.readers, damage: RecordingDamage()))
        await store.close()

        // Assert
        #expect(answering == .blindIndex)
        #expect(throughSeam.count == 3)
        #expect(throughSeam.flatMap(\.self).count == 70)
        #expect(throughSeam == direct)
    }

    /// Each view of an account's message search keeps its own sequence (P4, DC 14.5): a newer query in one view never
    /// supersedes the query of another.
    @Test func eachViewKeepsItsOwnSequence() async throws {
        // Arrange
        let store = try await Self.storeOfSeventyHits()
        let search = MessageSearchEngines(choice: .blindIndex).account(Self.parts(of: store))
        let field = search.view()
        let conversation = search.view()

        // Act
        let newer = try await field.firstPage(SearchQuery(text: UserText("pricing"), scope: .account, sequence: 9))
        let other = try await conversation.firstPage(SearchQuery(text: UserText("pricing"), scope: .account, sequence: 1))
        await store.close()

        // Assert
        guard case .page = newer, case .page(let page) = other else {
            Issue.record("one view's query superseded another view's")
            return
        }
        #expect(page.hits.count == SearchSession.pageSize)
    }

    /// The search file chosen in a process that links no engine for it answers with today's engine, and says so,
    /// so nothing claims the new engine answered.
    @Test func searchFileWithoutItsEngineAnswersWithTodaysAndSaysSo() async throws {
        // Arrange
        let store = try await Self.storeOfSeventyHits()
        let search = MessageSearchEngines(choice: .searchFile).account(Self.parts(of: store))

        // Act
        let answering = await search.answering
        let pages = try await Self.everyPage("pricing", of: search.view())
        await store.close()

        // Assert
        #expect(answering == .blindIndex)
        #expect(pages.flatMap(\.self).count == 70)
    }

    /// A test sets the switch: with the search file chosen and its engine given, the account's message search is that
    /// engine's, built once from the account's own parts.
    @Test func aTestChoosesTheSearchFileEngine() async throws {
        // Arrange
        let store = try await SearchStore.make()
        let maker = StandInFileEngine()
        let parts = Self.parts(of: store)

        // Act
        let search = MessageSearchEngines(choice: .searchFile, searchFile: maker).account(parts)
        let answering = await search.answering
        let outcome = try await search.view().firstPage(SearchQuery(text: UserText("pricing"), scope: .account, sequence: 1))
        await store.close()

        // Assert
        #expect(answering == .searchFile)
        #expect(maker.accounts == [parts.account])
        guard case .superseded = outcome else {
            Issue.record("today's engine answered where the search file's was chosen")
            return
        }
    }

    /// Today's engine chosen never builds the search file's engine, even where the process links it.
    @Test func todaysChoiceNeverBuildsTheSearchFileEngine() async throws {
        // Arrange
        let store = try await Self.storeOfSeventyHits()
        let maker = StandInFileEngine()

        // Act
        let search = MessageSearchEngines(choice: .blindIndex, searchFile: maker).account(Self.parts(of: store))
        let answering = await search.answering
        let pages = try await Self.everyPage("pricing", of: search.view())
        await store.close()

        // Assert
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

/// A stand-in of the search file's engine: it records the accounts it built for, and each of its views answers every
/// query `.superseded`, which today's engine never answers to a view's first query.
final class StandInFileEngine: SearchFileEngineMaking {
    /// The accounts built for, in order.
    private let built = Mutex<[AccountKey]>([])

    /// Nothing built yet.
    init() {}

    /// The accounts built for, in order.
    var accounts: [AccountKey] { built.withLock { $0 } }

    /// Records the account and answers with the stand-in.
    func account(_ parts: AccountSearchParts) -> any AccountMessageSearch {
        built.withLock { $0.append(parts.account) }
        return StandInFileSearch()
    }
}

/// The stand-in's account search.
struct StandInFileSearch: AccountMessageSearch, MessageSearching {
    /// The search file answers.
    var answering: SearchEngineChoice { .searchFile }

    /// Itself.
    func view() -> any MessageSearching { self }

    /// Superseded.
    func firstPage(_ query: SearchQuery) async throws(SearchFailure) -> SearchOutcome { .superseded }

    /// Superseded.
    func nextPage(_ query: SearchQuery, after cursor: SearchCursor) async throws(SearchFailure) -> SearchOutcome { .superseded }
}
