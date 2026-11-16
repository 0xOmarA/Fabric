import FabricTestSearchQuality
import Synchronization

/// The truth with one deliberate fault, to prove the yardstick sees it: each fault must lower the score it names or
/// break the rule it names (`YardstickSensitivityTests`).
final class WorseEngine: SearchEngineUnderTest {
    /// The faults.
    enum Fault: String, CaseIterable, Sendable, CustomStringConvertible {
        /// "Most Relevant" in a random (seeded) order.
        case randomOrder
        /// "Most Relevant" is newest first, as today.
        case newestFirst
        /// The words also match inside other words and at their beginnings, as today's post-filter does; newest first.
        case substringMatching
        /// Modifiers are ignored: every message holding the searched word is listed.
        case filterIgnored
        /// Each page after the first repeats the last hit of the page before.
        case duplicateAcrossPages
        /// Every mark starts one character late.
        case marksShiftedByOne
        /// Words an edit removed still find the message.
        case editedWordsFound
        /// "Newest" leaves out the oldest hit.
        case sortsDiffer
        /// The first page comes back in another order every second time it is asked.
        case unstableFirstPage
        /// Only the newest 100 matches are ranked; older ones follow newest first.
        case rankedAmongNewestHundred

        /// Its name.
        var description: String { rawValue }
    }

    /// The truth it starts from.
    let truth: TruthEngine
    /// Its fault.
    let fault: Fault
    /// How many first pages it answered (for `unstableFirstPage`).
    private let asked = Mutex(0)
    /// Every message's text folded, for `substringMatching`.
    private let folded: [String]

    /// The truth of `corpus` with `fault`.
    init(corpus: Corpus, fault: Fault) {
        truth = TruthEngine(corpus: corpus)
        self.fault = fault
        folded = fault == .substringMatching ? corpus.messages.map { ReferenceText.fold($0.text) } : []
    }

    /// One page of the faulty list.
    func page(_ request: YardstickRequest) async throws -> YardstickPage {
        var all = hits(request.query, order: request.order)
        let start = Int(request.after?.token ?? "0") ?? 0
        if fault == .unstableFirstPage, request.after == nil, request.order == .relevant {
            let count = asked.withLock { value in
                value += 1
                return value
            }
            if count % 2 == 0 {
                all = Array(all.prefix(TruthEngine.pageSize).reversed()) + all.dropFirst(TruthEngine.pageSize)
            }
        }
        let from = fault == .duplicateAcrossPages && start > 0 ? start - 1 : start
        let end = min(all.count, start + TruthEngine.pageSize)
        return YardstickPage(
            hits: Array(all[min(from, end)..<end]), next: end < all.count ? YardstickCursor(token: String(end)) : nil,
            work: CountedWork(examined: end - from, steps: 0))
    }

    /// Every hit under the fault.
    private func hits(_ text: String, order: YardstickOrder) -> [YardstickHit] {
        let corpus = truth.corpus
        let query = corpus.queries.first { $0.text == text }
        let right = truth.hits(text, order: order)
        switch fault {
        case .randomOrder:
            guard order == .relevant else { return right }
            var random = SeededRandom(seed: 99, stream: text)
            return right.map { ($0, random.next()) }.sorted { $0.1 < $1.1 }.map(\.0)
        case .newestFirst:
            return order == .relevant ? truth.hits(text, order: .newest) : right
        case .substringMatching:
            guard let query else { return right }
            let terms = query.words.map { ReferenceText.fold($0) }
            let found = corpus.messages.indices.filter { index in
                !corpus.messages[index].text.isEmpty && terms.allSatisfy { folded[index].contains($0) }
            }
            let ids = Set(right.map(\.message)).union(found.map { corpus.messages[$0].id })
            return sorted(ids, order).map { YardstickHit(message: $0, marks: truth.marks($0, query)) }
        case .filterIgnored:
            guard let query, query.queryClass.isFiltered else { return right }
            let ids = Set(query.grades.filter { $0.value == .outsideQuery || $0.value.gain > 0 }.keys).union(right.map(\.message))
            return sorted(ids, order).map { YardstickHit(message: $0, marks: truth.marks($0, query)) }
        case .duplicateAcrossPages, .unstableFirstPage:
            return right
        case .marksShiftedByOne:
            return right.map { hit in YardstickHit(message: hit.message, marks: hit.marks.map { MarkedRange(start: $0.start + 1, length: $0.length) }) }
        case .editedWordsFound:
            guard let query else { return right }
            let edited = query.grades.filter { $0.value == .removed }.keys.filter { id in
                if case .edited = corpus.message(id)?.history { true } else { false }
            }
            return right + edited.sorted().map { YardstickHit(message: $0, marks: []) }
        case .sortsDiffer:
            return order == .newest ? Array(right.dropLast()) : right
        case .rankedAmongNewestHundred:
            guard order == .relevant else { return right }
            let newest = truth.hits(text, order: .newest).prefix(100).map(\.message)
            let ranked = right.filter { newest.contains($0.message) }
            let rest = truth.hits(text, order: .newest).filter { !newest.contains($0.message) }
            return ranked + rest
        }
    }

    /// `ids` in `order` (newest first for "Most Relevant", as today).
    private func sorted(_ ids: Set<MessageID>, _ order: YardstickOrder) -> [MessageID] {
        let corpus = truth.corpus
        let byTime = ids.sorted { (corpus.message($0)?.time ?? 0, $0) < (corpus.message($1)?.time ?? 0, $1) }
        return order == .oldest ? byTime : byTime.reversed()
    }
}
