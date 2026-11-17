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
        /// "Newest" and "Oldest" are the "Most Relevant" list.
        case sortsIgnored
        /// A typing mistake is never corrected.
        case neverCorrects
        /// Dates are read in UTC.
        case datesInUTC
        /// Messages this Mac does not hold are listed.
        case listsUnheld
        /// The coverage note says nothing.
        case coverageSilent
        /// The coverage note gives no date and counts never-readable messages as waiting for keys.
        case coverageVague
        /// `OR` is a word: every clause, `OR` among them, must hold.
        case orAsWord
        /// A repeated modifier keeps its first value only.
        case firstValueOnly
        /// Mentions are read from the text: a pill is its shown name, `mentions:` is the name written anywhere.
        case mentionsAsText
        /// Every typing mistake is corrected, beyond T1's bounds, to words no message holds any more, and mixed in when
        /// the typed word is found.
        case correctsEverything

        /// Its name.
        var description: String { rawValue }
    }

    /// The truth it starts from.
    let truth: TruthEngine
    /// Its fault.
    let fault: Fault
    /// How many first pages it answered (for `unstableFirstPage`).
    private let asked = Mutex(0)
    /// Each list already made, by order and text.
    private let lists = Mutex<[String: [MessageID]]>([:])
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
        var all = ids(request.query, order: request.order)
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
        let note = truth.coverage(request.query)
        let coverage: [YardstickCoverage] =
            switch fault {
            case .coverageSilent: []
            case .coverageVague:
                note.map { YardstickCoverage(conversation: $0.conversation, searchedBackTo: nil, waitingForKeys: $0.waitingForKeys + $0.neverReadable, neverReadable: 0) }
            default: note
            }
        return YardstickPage(
            hits: all[min(from, end)..<end].map { hit($0, request.query) }, next: end < all.count ? YardstickCursor(token: String(end)) : nil,
            work: CountedWork(examined: end - from, steps: 0), coverage: coverage)
    }

    /// The hit of `id`, its marks shifted when that is the fault, and none for a message only an edit's old words find.
    private func hit(_ id: MessageID, _ text: String) -> YardstickHit {
        let right = truth.hit(id, text)
        switch fault {
        case .marksShiftedByOne:
            return YardstickHit(message: id, marks: right.marks.map { MarkedRange(start: $0.start + 1, length: $0.length) })
        default:
            return right
        }
    }

    /// Every message under the fault, each list made once.
    private func ids(_ text: String, order: YardstickOrder) -> [MessageID] {
        let key = "\(order) \(text)"
        if let made = lists.withLock({ $0[key] }) {
            return made
        }
        let made = faultyIDs(text, order: order)
        lists.withLock { $0[key] = made }
        return made
    }

    /// The list of `ids` before it is kept.
    private func faultyIDs(_ text: String, order: YardstickOrder) -> [MessageID] {
        let corpus = truth.corpus
        let query = truth.question(text)
        let right = truth.ids(text, order: order)
        switch fault {
        case .randomOrder:
            guard order == .relevant else { return right }
            var random = SeededRandom(seed: 99, stream: text)
            return right.map { ($0, random.next()) }.sorted { $0.1 < $1.1 }.map(\.0)
        case .newestFirst:
            return order == .relevant ? truth.ids(text, order: .newest) : right
        case .substringMatching:
            guard let query else { return right }
            let terms = query.words.map { ReferenceText.fold($0) }
            let found = corpus.messages.indices.filter { index in
                !corpus.messages[index].text.isEmpty && terms.allSatisfy { folded[index].contains($0) }
            }
            return sorted(Set(right).union(found.map { corpus.messages[$0].id }), order)
        case .filterIgnored:
            guard let query, query.queryClass.isFiltered else { return right }
            return sorted(Set(query.grades.filter { $0.value == .outsideQuery || $0.value.gain > 0 }.keys).union(right), order)
        case .duplicateAcrossPages, .unstableFirstPage, .marksShiftedByOne:
            return right
        case .editedWordsFound:
            guard let query else { return right }
            let edited = query.grades.filter { $0.value == .removed }.keys.filter { id in
                if case .edited = corpus.message(id)?.history { true } else { false }
            }
            return right + edited.sorted()
        case .sortsDiffer:
            return order == .newest ? Array(right.dropLast()) : right
        case .sortsIgnored:
            return truth.ids(text, order: .relevant)
        case .neverCorrects:
            guard let query, [.misspelling, .typoWithinBounds].contains(query.queryClass) else { return right }
            let typed = Set(query.words.flatMap(ReferenceText.foldedWords))
            return right.filter { id in ReferenceText.foldedWords(of: corpus.message(id)?.text ?? "").contains(where: typed.contains) }
        case .correctsEverything:
            guard let query, [.misspelling, .typoBeyondBounds, .typoInventedCorrection, .typoFoundRarely].contains(query.queryClass) else {
                return right
            }
            let corrected = query.grades.filter { $0.value == .outsideQuery || $0.value == .removed }.keys.sorted()
            // An excluded mistake corrected: "-paddel" read as "-paddle" drops the messages holding "paddle".
            let excluded = query.excluded.isEmpty ? right : right.filter { id in !(corpus.message(id)?.text.contains("paddle") ?? false) }
            return excluded + corrected.filter { !excluded.contains($0) }
        case .listsUnheld:
            guard let query else { return right }
            return right + query.grades.filter { $0.value == .notHeld }.keys.sorted()
        case .coverageSilent, .coverageVague:
            return right
        case .datesInUTC:
            guard let query, query.queryClass.isFiltered else { return right }
            let utc = Corpus(
                seed: corpus.seed, people: corpus.people, conversations: corpus.conversations, messages: [], queries: [], now: corpus.now,
                clock: ViewerClock(timeZone: "UTC"))
            let threads = ThreadIndex(corpus)
            let admitted = query.grades.keys.filter { id in
                guard let message = corpus.message(id) else { return false }
                var plain = query.filter
                plain.before = nil
                plain.after = nil
                plain.on = nil
                plain.during = nil
                let utcDay = utc.clock.day(containing: message.time)
                let dated = (query.filter.before.map { utcDay < $0 } ?? true) && (query.filter.after.map { utcDay > $0 } ?? true)
                    && (query.filter.on.map { utcDay == $0 } ?? true) && (query.filter.during.map { $0.contains(utcDay) } ?? true)
                return dated && plain.admits(message, in: corpus, threads: threads) && query.grades[id] != .removed
                    && !query.excluded.contains { ReferenceText.foldedWords(of: message.text).contains(ReferenceText.fold($0)) }
            }
            return sorted(Set(admitted), order)
        case .orAsWord:
            guard let query, query.queryClass == .orQuery else { return right }
            let words = query.text.split(separator: " ").map { ReferenceText.fold(String($0)) }.filter { !$0.contains(":") && !$0.hasPrefix("\"") }
            return right.filter { id in
                let held = Set(ReferenceText.foldedWords(of: corpus.message(id)?.text ?? ""))
                return words.allSatisfy(held.contains)
            }
        case .firstValueOnly:
            guard let query, query.queryClass == .orQuery, query.text.contains(":") else { return right }
            return Array(right.dropLast())
        case .mentionsAsText:
            guard let query else { return right }
            switch query.queryClass {
            case .mentionByUserID:
                return []
            case .mentionsFilter:
                let shown = query.filter.mentions.map { corpus.person($0).displayName } ?? ""
                return sorted(Set(query.grades.keys.filter { corpus.message($0)?.text.contains(shown) ?? false }), order)
            default:
                return right
            }
        case .rankedAmongNewestHundred:
            guard order == .relevant else { return right }
            let newest = Array(truth.ids(text, order: .newest).prefix(100))
            let chosen = Set(newest)
            return right.filter { chosen.contains($0) } + truth.ids(text, order: .newest).filter { !chosen.contains($0) }
        }
    }

    /// `ids` in `order` (newest first for "Most Relevant", as today).
    private func sorted(_ ids: Set<MessageID>, _ order: YardstickOrder) -> [MessageID] {
        let corpus = truth.corpus
        let byTime = ids.sorted { (corpus.message($0)?.time ?? 0, $0) < (corpus.message($1)?.time ?? 0, $1) }
        return order == .oldest ? byTime : byTime.reversed()
    }
}
