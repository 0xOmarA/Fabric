import FabricTestSearchQuality
import Synchronization

/// An engine that reads the truth: for a graded question, its relevant messages, best grade first and newest first
/// within a grade; for a pair question, its messages in the order the pairs ask; for one letter, the messages holding
/// it as a word. Marks are the matched words by the yardstick's reading. It is the ceiling of every score and keeps
/// every rule, so a deliberately worse engine (`WorseEngine`) built from it shows what one fault alone does.
final class TruthEngine: SearchEngineUnderTest {
    /// Hits per page.
    static let pageSize = 30

    /// The corpus.
    let corpus: Corpus
    /// The questions by text.
    private let questions: [String: GradedQuery]
    /// For each one-letter word, the messages holding it, newest first.
    private let letters: [String: [MessageID]]
    /// Each list already made, by order and text.
    private let lists = Mutex<[String: [MessageID]]>([:])
    /// Each coverage note already made, by scope.
    private let notes = Mutex<[String: [YardstickCoverage]]>([:])

    /// The truth of `corpus`.
    init(corpus: Corpus) {
        self.corpus = corpus
        var questions: [String: GradedQuery] = [:]
        for query in corpus.queries where questions[query.text] == nil {
            questions[query.text] = query
        }
        self.questions = questions
        var letters: [String: [MessageID]] = [:]
        for message in corpus.messages.reversed() where message.availability == .onThisMac {
            for word in Set(ReferenceText.foldedWords(of: message.text)) where word.count == 1 {
                letters[word, default: []].append(message.id)
            }
        }
        self.letters = letters
    }

    /// One page of the full list for `request`.
    func page(_ request: YardstickRequest) async throws -> YardstickPage {
        let all = ids(request.query, order: request.order)
        let start = Int(request.after?.token ?? "0") ?? 0
        let end = min(all.count, start + Self.pageSize)
        return YardstickPage(
            hits: all[start..<end].map { hit($0, request.query) }, next: end < all.count ? YardstickCursor(token: String(end)) : nil,
            work: CountedWork(examined: end - start, steps: 0), coverage: coverage(request.query))
    }

    /// The coverage note of `text`'s scope (its `in:`, or every conversation), made once per scope.
    func coverage(_ text: String) -> [YardstickCoverage] {
        let scope = questions[text]?.filter.conversation
        let key = scope.map { "\($0.index)" } ?? "all"
        if let made = notes.withLock({ $0[key] }) {
            return made
        }
        let made = corpus.coverage(in: scope)
        notes.withLock { $0[key] = made }
        return made
    }

    /// The hit of `id` for `text`, with its marks.
    func hit(_ id: MessageID, _ text: String) -> YardstickHit {
        YardstickHit(message: id, marks: questions[text].map { marks(id, $0) } ?? [])
    }

    /// Every message of `text` under `order`.
    func ids(_ text: String, order: YardstickOrder) -> [MessageID] {
        let key = "\(order) \(text)"
        if let made = lists.withLock({ $0[key] }) {
            return made
        }
        let made = sortedIDs(text, order: order)
        lists.withLock { $0[key] = made }
        return made
    }

    /// The list of `ids` before it is kept.
    private func sortedIDs(_ text: String, order: YardstickOrder) -> [MessageID] {
        let ids = relevantOrder(text)
        return switch order {
        case .relevant: ids
        case .newest: ids.sorted { time($0) > time($1) || (time($0) == time($1) && $0 < $1) }
        case .oldest: ids.sorted { time($0) < time($1) || (time($0) == time($1) && $0 < $1) }
        }
    }

    /// The question `text`, if the corpus asks it.
    func question(_ text: String) -> GradedQuery? {
        questions[text]
    }

    /// The messages of `text`, most relevant first.
    func relevantOrder(_ text: String) -> [MessageID] {
        guard let query = questions[text] else {
            return []
        }
        switch query.queryClass {
        case .singleLetter:
            return letters[ReferenceText.fold(text)] ?? []
        case .orderPair:
            return Self.pairOrder(query)
        default:
            return query.grades.filter { $0.value.gain > 0 }.keys.sorted { lhs, rhs in
                let left = query.grades[lhs]?.gain ?? 0
                let right = query.grades[rhs]?.gain ?? 0
                return left != right ? left > right : time(lhs) != time(rhs) ? time(lhs) > time(rhs) : lhs < rhs
            }
        }
    }

    /// The pair messages in an order that keeps every pair: a message's place is how many pairs' second it is
    /// downstream of (pairs form chains in the question book).
    private static func pairOrder(_ query: GradedQuery) -> [MessageID] {
        var depth: [MessageID: Int] = [:]
        for pair in query.orderedPairs {
            depth[pair.first] = depth[pair.first] ?? 0
        }
        for _ in query.orderedPairs {
            for pair in query.orderedPairs {
                depth[pair.second] = max(depth[pair.second] ?? 0, (depth[pair.first] ?? 0) + 1)
            }
        }
        let places = depth
        return places.keys.sorted { (places[$0] ?? 0, $0) < (places[$1] ?? 0, $1) }
    }

    /// The time of `id`.
    private func time(_ id: MessageID) -> Int64 {
        corpus.message(id)?.time ?? 0
    }

    /// The matched words of `id` for `query`: each word that is a searched word or another form of it (or begins with
    /// it, for a `*` query); for a phrase, the phrase's words.
    func marks(_ id: MessageID, _ query: GradedQuery) -> [MarkedRange] {
        let terms = query.words.flatMap(ReferenceText.foldedWords)
        let prefix = query.text.contains("*")
        return ReferenceText.words(of: corpus.message(id)?.text ?? "").filter { word in
            terms.contains { term in
                let match = ReferenceText.match(word.folded, term: term)
                return match == .whole || (prefix && match == .beginning)
            }
        }.map(\.range)
    }
}
