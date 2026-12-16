internal import FabricCore
package import FabricPresentation
internal import FabricSearch
internal import FabricSync
internal import Foundation

/// Fixed data for exercising page navigation, correction, highlighting and delayed answers.
/// Search accuracy and ranking use the index in FabricSearchTests. Here only the sample
/// company's names, terms and selected filters have meaning.
package struct SearchPageFixture: SearchResultsSource {
    private let people: [SampleSearchPerson]
    private let rooms: [SampleSearchRoom]
    private let messages: [SampleSearchMessage]
    var ranked = SearchRankingBound.everyMatch
    var orders = SearchPageSort.allCases
    var honoured = SearchHonouredFilters.every
    private let before: @Sendable (SearchPageRequest) async throws(SearchPageFailure) -> Void

    package init(
        people: [SampleSearchPerson], rooms: [SampleSearchRoom], messages: [SampleSearchMessage],
        before: @escaping @Sendable (SearchPageRequest) async throws(SearchPageFailure) -> Void = { _ in }
    ) {
        self.before = before
        self.people = people
        self.rooms = rooms
        self.messages = messages
    }

    package func sorts() async -> [SearchPageSort] { orders }
    package func filters() async -> SearchHonouredFilters { honoured }

    package func page(_ request: SearchPageRequest) async throws(SearchPageFailure) -> SearchResultsPage {
        try await before(request)
        let text = SearchFilterText(request.text)
        let unknown = text.values(of: .from).filter { value in !people.contains { $0.user.rawValue == value } }
        if !unknown.isEmpty {
            let unresolved = unknown.map { value in
                let prefix = value.trimmingCharacters(in: CharacterSet(charactersIn: "@")).prefix(2)
                return SearchUnresolvedFilter(modifier: .from, value: value, candidates: choices(.people, prefix: String(prefix)))
            }
            return SearchResultsPage(items: [], unresolved: unresolved)
        }
        let all = items(request.kind, text, request.sort)
        let offset: Int
        if let cursor = request.cursor {
            guard let index = Int(cursor.token), index >= 0 else { throw .cursorExpired }
            offset = index
        } else {
            offset = 0
        }
        let slice = all.dropFirst(offset).prefix(request.pageSize)
        let next = slice.endIndex < all.count ? SearchPageCursor(String(slice.endIndex)) : nil
        return SearchResultsPage(items: Array(slice), ranked: ranked, next: next)
    }

    package func counts(_ request: SearchPageRequest) async throws(SearchPageFailure) -> [SearchResultKind: SearchCount] {
        try await before(request)
        let text = SearchFilterText(request.text)
        return Dictionary(uniqueKeysWithValues: SearchResultKind.allCases.map { kind in
            (kind, .exact(items(kind, text, .newest).count))
        })
    }

    package func corrections(of term: String) async -> [String] {
        let fixes = ["pricng": "pricing", "lanch": "launch", "rolout": "rollout", "pricnig": "pricing", "jonha": "jonah"]
        return fixes[term.lowercased()].map { [$0] } ?? []
    }

    package func values(of facet: SearchFilterFacet, typed: String, for request: SearchPageRequest) async -> [SearchFacetValue] {
        choices(facet, prefix: typed.trimmingCharacters(in: .whitespaces))
    }

    private func choices(_ facet: SearchFilterFacet, prefix: String) -> [SearchFacetValue] {
        let all: [SearchFacetValue] = switch facet {
        case .people:
            people.map { SearchFacetValue(value: $0.user.rawValue, name: $0.name, mark: .person($0.user), recent: $0.recent) }
        case .conversations:
            rooms.map { SearchFacetValue(value: $0.clause, name: $0.shownName, mark: .room($0.mark), recent: $0.recent) }
        }
        let folded = prefix.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
        let matches = all.filter { folded.isEmpty || SearchNameWord.split($0.name).contains { $0.folded.hasPrefix(folded) } }
        return matches.filter(\.recent) + matches.filter { !$0.recent }
    }

    private func items(_ kind: SearchResultKind, _ text: SearchFilterText, _ sort: SearchPageSort) -> [SearchResultItem] {
        let terms = text.words.flatMap { SearchNameWord.split($0).map(\.folded) }
        guard !terms.isEmpty || text.hasFilters else { return [] }
        func matches(_ string: String) -> [SearchMatchSpan]? {
            let words = SearchNameWord.split(string)
            var spans: [SearchMatchSpan] = []
            for term in terms {
                let start = spans.count
                for word in words {
                    if word.folded == term {
                        spans.append(SearchMatchSpan(word.range, grade: word.lowered == term ? .accented : .folded))
                    } else if term == "pricing", word.folded == "price" || word.folded == "prices" {
                        spans.append(SearchMatchSpan(word.range, grade: .form))
                    }
                }
                if start == spans.count { return nil }
            }
            return spans.sorted { $0.range.lowerBound < $1.range.lowerBound }
        }

        switch kind {
        case .conversations:
            guard !text.hasFilters else { return [] }
            return rooms.compactMap { room in
                matches(room.name).map { .conversation(SearchConversationHit(conversation: room.conversation, matches: $0)) }
            }
        case .people:
            guard !text.hasFilters else { return [] }
            return people.compactMap { person in
                matches(person.name).map { .person(SearchPersonHit(user: person.user, name: person.name, direct: person.direct, matches: $0)) }
            }
        case .messages, .files:
            let authors = text.values(of: .from)
            let places = text.values(of: .in)
            let links = text.holds(.has, "link")
            let selected = messages.filter { message in
                (authors.isEmpty || authors.contains(message.sender.rawValue))
                    && (places.isEmpty || places.contains(message.room.rawValue) || places.contains(room(message.room)?.clause ?? ""))
                    && (!links || message.kinds.contains(.link))
            }
            if kind == .files {
                return selected.flatMap { message in
                    message.files.compactMap { file in
                        guard let spans = matches(file.name) else { return nil }
                        return .file(SearchFileHit(
                            event: message.event, room: message.room, file: file, sender: sender(of: message.sender),
                            roomName: room(message.room)?.shownName ?? "", sent: message.sent, matches: spans))
                    }
                }
            }
            let hits = selected.compactMap { message in matches(message.text).map { result(message, spans: $0) } }
            return hits.sorted { a, b in
                if sort == .relevance {
                    let first = a.matches.map(\.grade).min() ?? .form
                    let second = b.matches.map(\.grade).min() ?? .form
                    if first != second { return first > second }
                }
                let left = (a.record.sent, a.record.event.rawValue)
                let right = (b.record.sent, b.record.event.rawValue)
                return sort == .oldest ? left < right : left > right
            }.map(SearchResultItem.message)
        }
    }

    private func room(_ id: RoomId) -> SampleSearchRoom? {
        rooms.first { $0.room == id }
    }

    private func sender(of user: UserId) -> SearchSender {
        let person = people.first { $0.user == user }
        return SearchSender(user: user, name: person?.name ?? user.rawValue, photo: person?.photo)
    }

    private func result(_ message: SampleSearchMessage, spans: [SearchMatchSpan]) -> SearchMessageResult {
        let place = room(message.room)
        let root: EventId? = if case .thread(let root) = message.thread { root } else { nil }
        let context: SearchCardContext
        if let direct = place?.direct {
            context = .direct(person: sender(of: direct).name)
        } else if root != nil {
            context = .thread(roomName: place?.name ?? "", mark: place?.mark ?? .publicRoom)
        } else {
            context = .room(name: place?.name ?? "", mark: place?.mark ?? .publicRoom)
        }
        let record = SearchPageRecord(
            event: message.event, room: message.room, sender: message.sender, threadRoot: root,
            kinds: message.kinds, text: message.text, sent: message.sent)
        let author = sender(of: message.sender)
        return SearchMessageResult(
            record: record, matches: spans, senderName: author.name,
            context: context,
            standing: MessageHitStanding(conversation: .joined, event: .held), senderPhoto: author.photo)
    }
}
