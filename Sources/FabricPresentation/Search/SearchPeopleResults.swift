internal import FabricCore
internal import Foundation
internal import Synchronization

/// The results page's People kind over the one people source of search (`SearchPeopleSource`, the suggestions panel's
/// too: the owner's report of 2026-11-18, someone on his server he never wrote to did not appear): the people `inner`
/// lists, then the people this Mac knows, then the people of the account's homeserver's user directory, each person
/// once. Every other kind, count and filter is `inner`'s.
///
/// ```swift
/// let source = SearchPeopleResults(inner: engineSource, people: AccountSearchPeople(directory: local, server: profiles))
/// let page = try await source.page(SearchPageRequest(text: "priya", kind: .people, sort: .relevance))
/// ```
nonisolated package struct SearchPeopleResults: SearchResultsSource {
    /// The source of every kind but People's additions.
    private let inner: any SearchResultsSource
    /// Where people are found.
    private let people: any SearchPeopleSource
    /// The people found for the words asked last: a search's count and its page ask the homeserver once between them.
    private let last = LastPeople()

    /// `inner`, its People kind joined by `people`.
    package init(inner: any SearchResultsSource, people: any SearchPeopleSource) {
        self.inner = inner
        self.people = people
    }

    /// `inner`'s page; on People's first page, the people `people` finds that `inner` did not list follow its own.
    package func page(_ request: SearchPageRequest) async throws(SearchPageFailure) -> SearchResultsPage {
        let page = try await inner.page(request)
        guard request.kind == .people, request.cursor == nil, let words = Self.words(of: request.text) else {
            return page
        }
        let added = await found(words, beyond: page.items)
        guard !added.isEmpty else {
            return page
        }
        return SearchResultsPage(items: page.items + added, ranked: page.ranked, unresolved: page.unresolved, next: page.next)
    }

    /// `inner`'s counts, People's with the people `people` adds.
    package func counts(_ request: SearchPageRequest) async throws(SearchPageFailure) -> [SearchResultKind: SearchCount] {
        var counts = try await inner.counts(request)
        guard let words = Self.words(of: request.text) else {
            return counts
        }
        let listed = try await inner.page(SearchPageRequest(text: request.text, kind: .people, sort: request.sort)).items
        let added = await found(words, beyond: listed).count
        guard added > 0 else {
            return counts
        }
        counts[.people] =
            switch counts[.people] {
            case .exact(let count)?: .exact(count + added)
            case .atLeast(let count)?: .atLeast(count + added)
            case nil: .exact(listed.count + added)
            }
        return counts
    }

    /// `inner`'s corrections.
    package func corrections(of term: String) async -> [String] {
        await inner.corrections(of: term)
    }

    /// `inner`'s popover values.
    package func values(of facet: SearchFilterFacet, typed: String, for request: SearchPageRequest) async -> [SearchFacetValue] {
        await inner.values(of: facet, typed: typed, for: request)
    }

    /// `inner`'s orders.
    package func sorts() async -> [SearchPageSort] {
        await inner.sorts()
    }

    /// `inner`'s filters.
    package func filters() async -> SearchHonouredFilters {
        await inner.filters()
    }

    /// The words people are looked up by: the query's words when it holds no filter (People lists no filtered search,
    /// as the stand-in and the engine do), nil otherwise or when it holds none.
    static func words(of text: String) -> String? {
        let query = SearchFilterText(text)
        guard !query.hasFilters else {
            return nil
        }
        let words = query.words.joined(separator: " ")
        return words.isEmpty ? nil : words
    }

    /// The people known and in the directory for `words`, in that order, without those in `listed` or twice.
    private func found(_ words: String, beyond listed: [SearchResultItem]) async -> [SearchResultItem] {
        var seen = Set(listed.compactMap { item in if case .person(let hit) = item { hit.user } else { nil } })
        let found: [SearchPerson]
        if let kept = last.people(for: words) {
            found = kept
        } else {
            found = await people.known(matching: words) + (people.directory(matching: words) ?? [])
            last.keep(found, for: words)
        }
        var added: [SearchResultItem] = []
        for person in found where seen.insert(person.user).inserted {
            added.append(.person(SearchPersonHit(user: person.user, name: person.name, direct: false, matches: Self.spans(of: words, in: person.name))))
        }
        return added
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
}

/// The people found for the words asked last.
nonisolated final class LastPeople: Sendable {
    /// The words and their people.
    private let kept = Mutex<(words: String, people: [SearchPerson])?>(nil)

    /// The people kept for `words`, if they were the words asked last.
    func people(for words: String) -> [SearchPerson]? {
        kept.withLock { kept in kept?.words == words ? kept?.people : nil }
    }

    /// Keeps `people` as those of `words`.
    func keep(_ people: [SearchPerson], for words: String) {
        kept.withLock { $0 = (words, people) }
    }
}
