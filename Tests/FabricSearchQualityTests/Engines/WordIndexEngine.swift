import FabricTestSearchQuality
import Synchronization

/// A plain word index that takes changes (`IncrementalSearchEngine`): every word of every message this Mac holds,
/// matched whole by the yardstick's reading, newest first. It is not a search to measure; it shows that the freshness
/// scenario passes for an engine that applies every change, and its `stale` variant that the scenario catches one that
/// does not.
final class WordIndexEngine: IncrementalSearchEngine {
    /// Whether edits, deletions and decryptions are ignored once built (the deliberate fault).
    let stale: Bool
    /// The messages held now, by id.
    private let held: Mutex<[MessageID: Message]>
    /// Messages waiting for keys, by id.
    private let waiting: Mutex<[MessageID: Message]>

    /// The index of `corpus`.
    init(corpus: Corpus, stale: Bool = false) {
        self.stale = stale
        held = Mutex(Dictionary(corpus.messages.filter { $0.availability == .onThisMac && !$0.text.isEmpty }.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first }))
        waiting = Mutex(Dictionary(corpus.messages.filter { $0.availability == .waitingForKeys }.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first }))
    }

    /// Takes one change (all of them, unless stale; a stale index takes only additions).
    func apply(_ change: CorpusChange) async throws {
        switch change {
        case .added(let message):
            held.withLock { $0[message.id] = message }
        case .edited(let id, let text):
            guard !stale else { return }
            held.withLock { messages in
                guard let old = messages[id] else { return }
                messages[id] = Message(id: id, conversation: old.conversation, sender: old.sender, time: old.time, text: text)
            }
        case .deleted(let id):
            guard !stale else { return }
            _ = held.withLock { $0.removeValue(forKey: id) }
        case .decrypted(let id):
            guard !stale, let message = waiting.withLock({ $0.removeValue(forKey: id) }) else { return }
            held.withLock { $0[id] = message.with(.onThisMac) }
        }
    }

    /// Every message holding every word of the query, newest first, on one page.
    func page(_ request: YardstickRequest) async throws -> YardstickPage {
        let terms = ReferenceText.foldedWords(of: request.query)
        let messages = held.withLock { Array($0.values) }
        let hits = messages.filter { message in
            let words = ReferenceText.words(of: message.text)
            return !terms.isEmpty && terms.allSatisfy { ReferenceText.bestMatch(of: $0, in: words) == .whole }
        }.sorted { ($0.time, $0.id) > ($1.time, $1.id) }
        return YardstickPage(hits: hits.map { YardstickHit(message: $0.id, marks: []) }, next: nil, work: CountedWork(examined: messages.count, steps: 0))
    }
}
