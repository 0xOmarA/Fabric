import FabricTestSearchQuality
import Foundation
import Synchronization

/// The spec's starting weights (R10) as an engine, over the yardstick's own reading of words: every message holding
/// every searched word is scored quality + closeness + use + person + marks − age and listed best first (ties to the
/// newest, then the id, R9). It reads a question's modifiers from the question book instead of parsing them, so it
/// judges ranking alone. It shows two things: that the question book's order pairs follow from the spec's own weights
/// and not only from the book (the truth engine orders pairs as the book says), and which classes the starting weights
/// lose, which is where tuning starts.
final class StartingWeightsEngine: SearchEngineUnderTest {
    /// Hits per page.
    static let pageSize = 30

    /// The corpus.
    let corpus: Corpus
    /// Every message's words.
    private let words: [[ReferenceText.Word]]
    /// Every message's text, folded.
    private let folded: [String]
    /// Each question's scored matches, made once.
    private let scored = Mutex<[String: [(id: MessageID, score: Double, time: Int64)]]>([:])
    /// Conversations the viewer uses (R7): opened on 3 of the last 14 days, or written in during the last 30.
    private let used: Set<ConversationID>
    /// People the viewer has a direct conversation with (R8).
    private let known: Set<PersonID>
    /// The questions by text.
    private let questions: [String: GradedQuery]
    /// Who wrote in each thread.
    private let threads: ThreadIndex
    /// Each list already made, by order and text.
    private let lists = Mutex<[String: [MessageID]]>([:])

    /// The engine over `corpus`.
    init(corpus: Corpus) {
        self.corpus = corpus
        words = corpus.messages.map { ReferenceText.words(of: $0.text) }
        folded = corpus.messages.map { ReferenceText.fold($0.text) }
        let month = corpus.now - 30 * 86_400_000
        let wrote = Set(corpus.messages.filter { $0.sender == corpus.viewer.id && $0.time >= month }.map(\.conversation))
        used = Set(corpus.conversations.filter { $0.openDays >= 3 }.map(\.id)).union(wrote)
        known = Set(corpus.conversations.filter { $0.kind == .direct }.flatMap(\.members)).subtracting([corpus.viewer.id])
        questions = Dictionary(corpus.queries.map { ($0.text, $0) }, uniquingKeysWith: { first, _ in first })
        threads = ThreadIndex(corpus)
    }

    /// One page.
    func page(_ request: YardstickRequest) async throws -> YardstickPage {
        let all = ids(request.query, order: request.order)
        let start = Int(request.after?.token ?? "0") ?? 0
        let end = min(all.count, start + Self.pageSize)
        return YardstickPage(
            hits: all[start..<end].map { YardstickHit(message: $0, marks: []) }, next: end < all.count ? YardstickCursor(token: String(end)) : nil,
            work: CountedWork(examined: end - start, steps: 0))
    }

    /// The list of `text` under `order`, made once.
    private func ids(_ text: String, order: YardstickOrder) -> [MessageID] {
        let key = "\(order) \(text)"
        if let made = lists.withLock({ $0[key] }) {
            return made
        }
        let scored = cachedScores(text)
        let made: [MessageID] =
            switch order {
            case .relevant: scored.sorted { ($0.score, $0.time, $1.id) > ($1.score, $1.time, $0.id) }.map(\.id)
            case .newest: scored.sorted { ($0.time, $1.id) > ($1.time, $0.id) }.map(\.id)
            case .oldest: scored.sorted { ($0.time, $0.id) < ($1.time, $1.id) }.map(\.id)
            }
        lists.withLock { $0[key] = made }
        return made
    }

    /// The scores of `text`, made once.
    private func cachedScores(_ text: String) -> [(id: MessageID, score: Double, time: Int64)] {
        if let made = scored.withLock({ $0[text] }) {
            return made
        }
        let made = scores(text)
        scored.withLock { $0[text] = made }
        return made
    }

    /// Every matching message with its R10 score.
    private func scores(_ text: String) -> [(id: MessageID, score: Double, time: Int64)] {
        let question = questions[text]
        let typed = question?.words ?? text.split(separator: " ").map(String.init)
        let terms = typed.flatMap(ReferenceText.foldedWords)
        let rawTerms = typed.flatMap { $0.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map { $0.lowercased() } }
        let prefix = text.contains("*")
        let excluded = Set((question?.excluded ?? []).map(ReferenceText.fold))
        let stems = terms.map { term in
            [term] + ReferenceText.lemmas(of: term).map { $0.hasSuffix("e") || $0.hasSuffix("y") ? String($0.dropLast()) : $0 }.filter { !$0.isEmpty }
        }
        return corpus.messages.indices.compactMap { index in
            let message = corpus.messages[index]
            guard stems.allSatisfy({ $0.contains { folded[index].contains($0) } }) else { return nil }
            guard !message.text.isEmpty, message.availability == .onThisMac, !words[index].contains(where: { excluded.contains($0.folded) }) else {
                return nil
            }
            if let question, !question.filter.isEmpty, !question.filter.admits(message, in: corpus, threads: threads) { return nil }
            if let phrases = question?.phrases, !phrases.allSatisfy({ ReferenceText.holdsPhrase($0, in: words[index]) }) { return nil }
            guard let quality = quality(terms, rawTerms, prefix: prefix, in: index) else { return nil }
            let days = Double(max(0, corpus.now - message.time)) / 86_400_000
            let score =
                quality.value + closeness(quality.positions) + (used.contains(message.conversation) ? 3 : 0)
                + (known.contains(message.sender) ? 2 : 0) + (message.isPinned || !message.reactions.isEmpty ? 1 : 0)
                + (message.sender == corpus.viewer.id ? 1 : 0) - min(10, log2(1 + days))
            return (message.id, score, message.time)
        }
    }

    /// The weakest term's quality (10 the same word with the same accents, 9 folded, 7 another form, 5 a beginning for
    /// a `*` query) and the first position of each term, or nil when a term is missing.
    private func quality(_ terms: [String], _ raw: [String], prefix: Bool, in index: Int) -> (value: Double, positions: [Int])? {
        let words = self.words[index]
        let text = corpus.messages[index].text
        var weakest = 10.0
        var positions: [Int] = []
        for (offset, term) in terms.enumerated() {
            if term.unicodeScalars.contains(where: Self.isCJK) {
                guard folded[index].contains(term) else { return nil }
                weakest = min(weakest, 9)
                positions.append(words.firstIndex { $0.folded.contains(term) } ?? 0)
                continue
            }
            let candidates: [(Double, Int)] = words.enumerated().compactMap { position, word in
                switch ReferenceText.match(word.folded, term: term) {
                case .whole:
                    guard word.folded != term else {
                        if Self.isCompoundPart(text, word.range) {
                            return (8, position)
                        }
                        let typed = offset < raw.count ? raw[offset] : term
                        let written = (ReferenceText.substring(text, word.range) ?? "").lowercased()
                        return (written == typed ? 10 : 9, position)
                    }
                    return (7, position)
                case .beginning: return prefix ? (5, position) : nil
                case .inside, nil: return nil
                }
            }
            guard let best = candidates.max(by: { $0.0 < $1.0 }) else { return nil }
            weakest = min(weakest, best.0)
            positions.append(best.1)
        }
        return (weakest, positions)
    }

    /// Han, Hiragana and Katakana, which match as a sequence anywhere in a run (M20).
    private static func isCJK(_ scalar: Unicode.Scalar) -> Bool {
        (0x3040...0x30FF).contains(scalar.value) || (0x3400...0x9FFF).contains(scalar.value)
    }

    /// Whether the word at `range` is joined to another word by one of M2's joiners (`snake_case`, `PR-1234`): a part
    /// of a compound (quality 8).
    private static func isCompoundPart(_ text: String, _ range: MarkedRange) -> Bool {
        let units = Array(text.utf16)
        let joiners = Set("_-./:@#+'".utf16)
        func isWordUnit(_ unit: UInt16) -> Bool {
            Unicode.Scalar(unit).map { $0.properties.isAlphabetic || $0.properties.numericType != nil } ?? false
        }
        let before = range.start >= 2 && joiners.contains(units[range.start - 1]) && isWordUnit(units[range.start - 2])
        let after = range.end + 1 < units.count && joiners.contains(units[range.end]) && isWordUnit(units[range.end + 1])
        return before || after
    }

    /// R10's closeness: 6 adjacent in query order, 4 within eight words in order, 3 within eight in any order, else 0.
    private func closeness(_ positions: [Int]) -> Double {
        guard positions.count > 1, let first = positions.min(), let last = positions.max() else { return 0 }
        let inOrder = positions == positions.sorted()
        if inOrder, zip(positions, positions.dropFirst()).allSatisfy({ $1 == $0 + 1 }) { return 6 }
        if last - first <= 8 { return inOrder ? 4 : 3 }
        return 0
    }
}
