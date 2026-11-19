import FabricCore
import FabricPresentation
import FabricSearch
import Foundation
import Synchronization
import Testing

/// The results page's People kind over search's one people source (the owner's report of 2026-11-18, item 2: someone on
/// his server he never wrote to did not appear). Each test names the mistake it fails on.
@MainActor
@Suite
struct SearchPeopleResultsTests {
    /// Mistake: the homeserver's user directory never asked for the People kind, the people this Mac knows left out, a
    /// person listed twice (once by the engine and once by the directory), the directory's people placed before the
    /// engine's, or the directory asked for a count (every search counts, and an unanswered directory held every page).
    @Test func peopleFoundBeyondTheEngineFollowItsOwnOncePerPerson() async throws {
        // Arrange
        let priya = try UserId("@priya:example.org")
        let noor = try UserId("@noor:example.org")
        let nadia = try UserId("@nadia:elsewhere.org")
        let people = FixedPeople(
            known: [SearchPerson(user: priya, name: "Priya Shah"), SearchPerson(user: noor, name: "Noor Haddad")],
            directory: [SearchPerson(user: noor, name: "Noor Haddad"), SearchPerson(user: nadia, name: "Nadia Shah")])
        let source = SearchPeopleResults(inner: try Self.standIn(), people: people)

        // Act
        let page = try await source.page(SearchPageRequest(text: "shah", kind: .people, sort: .relevance))
        let counts = try await source.counts(SearchPageRequest(text: "shah", kind: .messages, sort: .relevance))

        // Assert
        #expect(Self.users(page) == [priya, noor, nadia])
        #expect(counts[.people] == .exact(2), "the engine's Priya and the known Noor; the directory is not asked for a count")
        #expect(people.asked == 1, "only the People page asks the homeserver")
        let nadiaHit = page.items.compactMap { item in if case .person(let hit) = item, hit.user == nadia { hit } else { nil } }.first
        #expect(nadiaHit?.matches == [SearchMatchSpan(6..<10, grade: .beginning)])
    }

    /// Mistake: people added to a filtered search (People lists none), to a later page, or to another kind; or a guest's
    /// unanswered directory dropping the known people.
    @Test func onlyPeoplesFirstUnfilteredPageTakesThem() async throws {
        // Arrange
        let noor = try UserId("@noor:example.org")
        let people = FixedPeople(known: [SearchPerson(user: noor, name: "Noor Haddad")], directory: nil)
        let source = SearchPeopleResults(inner: try Self.standIn(), people: people)

        // Act
        let unfiltered = try await source.page(SearchPageRequest(text: "noor", kind: .people, sort: .relevance))
        let filtered = try await source.page(SearchPageRequest(text: "noor from:@ava:example.org", kind: .people, sort: .relevance))
        let messages = try await source.page(SearchPageRequest(text: "noor", kind: .messages, sort: .relevance))

        // Assert
        #expect(Self.users(unfiltered) == [noor])
        #expect(filtered.items.isEmpty)
        #expect(Self.users(messages).isEmpty)
    }

    /// The company stand-in.
    static func standIn() throws -> SearchStandInSource {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        let today = try #require(calendar.date(from: DateComponents(year: 2026, month: 11, day: 16, hour: 12)))
        return SearchStandInSource(corpus: try SearchStandInCorpus.company(today: today, calendar: calendar))
    }

    /// The people a page lists, in order.
    static func users(_ page: SearchResultsPage) -> [UserId] {
        page.items.compactMap { item in if case .person(let hit) = item { hit.user } else { nil } }
    }
}

/// People the test sets: those this Mac knows and the directory's (nil: not asked, as for a guest).
final class FixedPeople: SearchPeopleSource {
    /// This Mac's people.
    let known: [SearchPerson]
    /// The directory's people.
    let directory: [SearchPerson]?
    /// How many times the directory was asked.
    private let asks = Mutex(0)

    /// These people.
    init(known: [SearchPerson], directory: [SearchPerson]?) {
        self.known = known
        self.directory = directory
    }

    /// How many times the directory was asked.
    var asked: Int {
        asks.withLock { $0 }
    }

    /// This Mac's people.
    func known(matching text: String) async -> [SearchPerson] {
        known
    }

    /// The directory's people.
    func directory(matching text: String) async -> [SearchPerson]? {
        asks.withLock { $0 += 1 }
        return directory
    }
}
