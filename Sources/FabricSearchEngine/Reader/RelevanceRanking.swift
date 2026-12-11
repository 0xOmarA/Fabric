package import FabricCore
internal import Foundation

/// Where one phrase of a `MatchPlan` matched in a row: what the index reports per match (FTS5's `xInst`).
package struct PhraseInstance: Sendable, Hashable {
    /// The phrase's number in the plan.
    package let phrase: Int
    /// The word position of its first token.
    package let offset: Int

    /// An instance from its parts.
    package init(phrase: Int, offset: Int) {
        self.phrase = phrase
        self.offset = offset
    }
}

/// One matching row as the walk reads it: its key, the facts R10 needs from its record, and its instances.
package struct MatchedRow: Sendable, Hashable {
    /// The document key.
    package let key: SearchDocKey
    /// Its conversation.
    package let room: RoomId
    /// Its sender.
    package let sender: UserId
    /// What it is besides its text.
    package let kinds: SearchMessageKinds
    /// Where each phrase of the plan matched.
    package let instances: [PhraseInstance]

    /// Whether the row matched by its retained body beyond the mention ledger's reach.
    package let olderMention: Bool

    /// A row from its parts.
    package init(
        key: SearchDocKey, room: RoomId, sender: UserId, kinds: SearchMessageKinds, instances: [PhraseInstance], olderMention: Bool = false
    ) {
        self.key = key
        self.room = room
        self.sender = sender
        self.kinds = kinds
        self.instances = instances
        self.olderMention = olderMention
    }
}

/// R10's score of one match, as the spec writes it (search spec 3.3):
///
/// score = quality + closeness + use + person + marks − age, where quality is the weakest term's grade (R4),
/// closeness 6 for the terms adjacent in query order, 4 within eight words in query order, 3 within eight words in
/// any order (R5), use 3 (R7), person 2 (R8), marks 1 for a pin or a reaction and 1 for this person's own message,
/// and age log2(1 + age in days) capped at 10, counted from `rankedAt`.
///
/// Every part but age has a ceiling, so `bestPossible(at:)` bounds what any match at a key or older can score: the
/// walk stops there (search engine options section 2).
package struct RelevanceRanking: Sendable {
    /// Closeness of terms adjacent in query order.
    static let adjacent = 6
    /// Closeness of terms within eight words, in query order.
    static let nearInOrder = 4
    /// Closeness of terms within eight words, in any order.
    static let near = 3
    /// The words a "near" span may cover.
    static let nearSpan = 8
    /// A used conversation (R7).
    static let usedConversation = 3
    /// A person this person exchanges messages with (R8).
    static let knownPerson = 2
    /// A pinned message or one with reactions.
    static let marked = 1
    /// This person's own message.
    static let own = 1
    /// The largest age penalty.
    static let ageCap = 10.0
    /// Milliseconds in a day.
    static let day = 86_400_000.0

    /// The plan whose instances are scored.
    let plan: MatchPlan
    /// This person's use of conversations and people.
    let use: UseFacts
    /// The instant ages are counted from, milliseconds.
    let rankedAt: Int64
    /// The most quality, closeness, use, person and marks together can add.
    let ceiling: Int
    /// The largest boosts the query could get from its senders and conversations.
    let senderCeiling: Int
    let usedCeiling: Int
    /// Compound and accent probes can change a grade at one position. Simple words need only their best grade.
    let combinesPositions: Bool
    /// The ranking of `plan`'s matches for this person at `rankedAt`.
    init(plan: MatchPlan, use: UseFacts, rankedAt: Int64, query: EngineQuery? = nil) {
        self.plan = plan
        self.use = use
        self.rankedAt = rankedAt
        combinesPositions = plan.phrases.contains { $0.effect != .grades }
        let rooms = Self.requiredValues(in: query) { field -> RoomId? in
            if case .conversation(let room) = field { return room }
            return nil
        } ?? query?.visible
        let senders = Self.requiredValues(in: query) { field -> UserId? in
            if case .sender(let sender) = field { return sender }
            return nil
        }
        let mostFromSender = senders.map { allowed in
            allowed.map { (use.people.contains($0) ? Self.knownPerson : 0) + ($0 == use.me ? Self.own : 0) }.max() ?? 0
        } ?? max(use.people.isEmpty ? 0 : Self.knownPerson, Self.own + (use.people.contains(use.me) ? Self.knownPerson : 0))
        let canBeUsed = rooms.map { !$0.isDisjoint(with: use.usedConversations) } ?? !use.usedConversations.isEmpty
        senderCeiling = mostFromSender
        usedCeiling = canBeUsed ? Self.usedConversation : 0
        ceiling = plan.qualityCeiling + (plan.textRequirements > 1 ? Self.adjacent : 0) + usedCeiling + senderCeiling + Self.marked
    }

    /// An all-positive requirement of one field restricts every match to one of its values. Mixed ORs do not.
    private static func requiredValues<Value: Hashable>(in query: EngineQuery?, value: (FieldToken) -> Value?) -> Set<Value>? {
        var required: Set<Value>?
        for requirement in query?.requirements ?? [] {
            let allowed = requirement.anyOf.compactMap { condition -> Value? in
                guard !condition.excluded, case .field(let field) = condition.clause else { return nil }
                return value(field)
            }
            guard !allowed.isEmpty, allowed.count == requirement.anyOf.count else { continue }
            required = required.map { $0.intersection(allowed) } ?? Set(allowed)
        }
        return required
    }

    /// The grades of a whole literal word.
    static let wholeGrades: Set<Int> = [MatchGrade.folded.rawValue, MatchGrade.accented.rawValue]

    /// Whether every text requirement of `row` matched a whole word. Such a match ranks before one that holds a term
    /// only as part of a longer word, whatever their ages. When a compound part can compete with a form, both
    /// follow R4's score order below the whole literals. Otherwise, a form and a whole word compete by score (R10).
    func isWhole(_ row: MatchedRow, matchesCompoundParts: Bool = false) -> Bool {
        isWhole(requirementGrades(row.instances), matchesCompoundParts: matchesCompoundParts)
    }

    private func isWhole(_ grades: [Int], matchesCompoundParts: Bool) -> Bool {
        grades.allSatisfy {
            $0 == 0 || Self.wholeGrades.contains($0) || (!matchesCompoundParts && $0 == MatchGrade.form.rawValue)
        }
    }

    /// R10's score of `row`.
    func score(_ row: MatchedRow) -> Double {
        Double(quality(row.instances) + closeness(row.instances) + context(row)) - age(row.key)
    }

    /// The walk uses both values, so it extracts the phrase grades only once per match.
    func rank(_ row: MatchedRow, matchesCompoundParts: Bool) -> (score: Double, whole: Bool) {
        let grades = requirementGrades(row.instances)
        let quality = grades.lazy.filter { $0 > 0 }.min() ?? 0
        let score = Double(quality + closeness(row.instances) + context(row)) - age(row.key)
        return (score, isWhole(grades, matchesCompoundParts: matchesCompoundParts))
    }

    /// The most any match at `key` or older can score: age only grows going back.
    func bestPossible(at key: SearchDocKey) -> Double {
        Double(ceiling) - age(key)
    }

    /// The age penalty of a message at `key`: log2(1 + days), at most 10; a message newer than `rankedAt` is 0
    /// days old.
    func age(_ key: SearchDocKey) -> Double {
        let days = Double(max(0, rankedAt - key.milliseconds)) / Self.day
        return min(Self.ageCap, log2(1 + days))
    }

    /// Use, person and marks.
    func context(_ row: MatchedRow) -> Int {
        (use.usedConversations.contains(row.room) ? Self.usedConversation : 0)
            + (use.people.contains(row.sender) ? Self.knownPerson : 0)
            + (row.kinds.contains(.pin) || row.kinds.contains(.reaction) ? Self.marked : 0)
            + (row.sender == use.me ? Self.own : 0)
    }

    /// The grade of the weakest text requirement, each at the best grade it matched with (R4); 0 for a query of
    /// filters only. A requirement met only through a field alternative has no grade and is left out. At a position
    /// a compound-part mark matched, the requirement grades at most `part` (M11): the part's own word token matches
    /// there too; where the analyser's accent probe matched, at most `folded` (M18).
    func quality(_ instances: [PhraseInstance]) -> Int {
        let grades = requirementGrades(instances)
        return grades.filter { $0 > 0 }.min() ?? 0
    }

    /// Each text requirement's best grade over its positions, 0 where it matched no text.
    func requirementGrades(_ instances: [PhraseInstance]) -> [Int] {
        if !combinesPositions {
            var grades = [Int](repeating: 0, count: plan.textRequirements)
            for instance in instances {
                let phrase = plan.phrases[instance.phrase]
                if case .text(let requirement) = phrase.role {
                    grades[requirement] = max(grades[requirement], phrase.grade.rawValue)
                }
            }
            return grades
        }
        var best = [[Int: Int]](repeating: [:], count: plan.textRequirements)
        var parts = [Set<Int>](repeating: [], count: plan.textRequirements)
        var accented = [Set<Int>](repeating: [], count: plan.textRequirements)
        for instance in instances {
            let phrase = plan.phrases[instance.phrase]
            guard case .text(let requirement) = phrase.role else {
                continue
            }
            switch phrase.effect {
            case .grades: best[requirement][instance.offset] = max(best[requirement][instance.offset] ?? 0, phrase.grade.rawValue)
            case .marksPart: parts[requirement].insert(instance.offset)
            case .capsAccent: accented[requirement].insert(instance.offset)
            }
        }
        return (0..<plan.textRequirements).map { requirement -> Int in
            let positions = Set(best[requirement].keys).union(parts[requirement])
            return positions.map { position in
                var grade = best[requirement][position] ?? MatchGrade.part.rawValue
                if accented[requirement].contains(position) {
                    grade = min(grade, MatchGrade.folded.rawValue)
                }
                return parts[requirement].contains(position) ? min(grade, MatchGrade.part.rawValue) : grade
            }.max() ?? 0
        }
    }

    /// R5's closeness of the text requirements' instances, in the requirements' order.
    func closeness(_ instances: [PhraseInstance]) -> Int {
        guard plan.textRequirements > 1 else {
            return 0
        }
        var spans = [[WordSpan]](repeating: [], count: plan.textRequirements)
        for instance in instances {
            let phrase = plan.phrases[instance.phrase]
            guard case .text(let requirement) = phrase.role else {
                continue
            }
            spans[requirement].append(WordSpan(start: instance.offset, end: instance.offset + phrase.length - 1))
        }
        guard spans.allSatisfy({ !$0.isEmpty }) else {
            return 0
        }
        if WordSpan.chain(spans, adjacent: true) != nil {
            return Self.adjacent
        }
        if let width = WordSpan.chain(spans, adjacent: false), width <= Self.nearSpan {
            return Self.nearInOrder
        }
        return WordSpan.narrowestWindow(spans) <= Self.nearSpan ? Self.near : 0
    }
}

/// The word positions one instance covers, both ends included.
struct WordSpan: Sendable, Hashable {
    /// The first position.
    let start: Int
    /// The last position.
    let end: Int

    /// The narrowest width (words from the first chain member's start to the last's end) of a chain taking one
    /// span from each group in order, each starting after the one before ends (`adjacent`: right after it); nil when
    /// there is none.
    static func chain(_ groups: [[WordSpan]], adjacent: Bool) -> Int? {
        // For each span of the current group, the latest start of a chain ending in it.
        var latestStart = groups[0].map { Optional($0.start) }
        for index in 1..<groups.count {
            let previous = groups[index - 1]
            let reachable = zip(previous, latestStart).compactMap { span, start in start.map { (end: span.end, start: $0) } }
            guard !reachable.isEmpty else { return nil }
            if reachable.count == 1, let only = reachable.first {
                latestStart = groups[index].map { span in
                    (adjacent ? span.start == only.end + 1 : span.start > only.end) ? only.start : nil
                }
            } else if adjacent {
                // Only chains ending immediately before this span can extend it.
                let startsByEnd = Dictionary(reachable.map { ($0.end, $0.start) }, uniquingKeysWith: max)
                latestStart = groups[index].map { startsByEnd[$0.start - 1] }
            } else {
                // Sorted by end, each prefix can answer the latest start among all chains ending before a span.
                let ordered = reachable.sorted { $0.end < $1.end }
                var latest = Int.min
                let prefix = ordered.map { chain in
                    latest = max(latest, chain.start)
                    return latest
                }
                latestStart = groups[index].map { span in
                    var low = 0
                    var high = ordered.count
                    while low < high {
                        let middle = low + (high - low) / 2
                        if ordered[middle].end < span.start {
                            low = middle + 1
                        } else {
                            high = middle
                        }
                    }
                    return low > 0 ? prefix[low - 1] : nil
                }
            }
        }
        let widths = zip(groups[groups.count - 1], latestStart).compactMap { span, start in start.map { span.end - $0 + 1 } }
        return widths.min()
    }

    /// The narrowest width of a window holding one span of every group, in any order.
    static func narrowestWindow(_ groups: [[WordSpan]]) -> Int {
        let events = groups.enumerated().flatMap { group, spans in spans.map { (span: $0, group: group) } }
            .sorted { ($0.span.start, $0.span.end) < ($1.span.start, $1.span.end) }
        var inWindow = [Int](repeating: 0, count: groups.count)
        var covered = 0
        var left = 0
        var best = Int.max
        // Keep the largest end in the sliding window without walking the entire window at each step.
        var ends: [Int] = []
        var firstEnd = 0
        for right in events.indices {
            while ends.count > firstEnd, let last = ends.last, events[last].span.end <= events[right].span.end {
                ends.removeLast()
            }
            ends.append(right)
            if inWindow[events[right].group] == 0 {
                covered += 1
            }
            inWindow[events[right].group] += 1
            while covered == groups.count {
                let width = events[ends[firstEnd]].span.end - events[left].span.start + 1
                best = min(best, width)
                if ends[firstEnd] == left { firstEnd += 1 }
                inWindow[events[left].group] -= 1
                if inWindow[events[left].group] == 0 {
                    covered -= 1
                }
                left += 1
            }
        }
        return best
    }
}

/// The best `capacity` matches offered so far, best first: higher score, then the newer millisecond, then the lower
/// tie (R9; keys are unique, so the order is total and the same on every run).
struct TopRanked: Sendable {
    /// One kept match.
    struct Entry: Sendable, Hashable {
        /// R10's score.
        let score: Double
        /// Whether every term matched a whole word (`RelevanceRanking.isWhole`).
        let whole: Bool
        /// The match.
        let row: MatchedRow
    }

    /// How many are kept.
    let capacity: Int
    /// The kept matches, best first.
    private(set) var entries: [Entry] = []
    /// Matches offered, kept or not.
    private(set) var offered = 0

    /// An empty list keeping `capacity`.
    init(capacity: Int) {
        self.capacity = capacity
    }

    /// Whether `capacity` matches are kept.
    var isFull: Bool { entries.count >= capacity }

    /// The score a match must beat to enter, once full.
    var threshold: Double? { isFull ? entries.last?.score : nil }

    /// Offers a match.
    mutating func offer(_ row: MatchedRow, score: Double, whole: Bool) {
        offered += 1
        let entry = Entry(score: score, whole: whole, row: row)
        if isFull, let last = entries.last, !Self.precedes(entry, last) {
            return
        }
        let index = entries.firstIndex { Self.precedes(entry, $0) } ?? entries.count
        entries.insert(entry, at: index)
        if entries.count > capacity {
            entries.removeLast()
        }
    }

    /// Whether `lhs` ranks before `rhs`: a whole-word match before a part-of-word one; then the higher score; on a tie
    /// the newer millisecond, then the lower tie of the same millisecond, the order the messages were stored in (R9),
    /// as Newest and Oldest list them.
    static func precedes(_ lhs: Entry, _ rhs: Entry) -> Bool {
        if lhs.whole != rhs.whole {
            return lhs.whole
        }
        if lhs.score != rhs.score {
            return lhs.score > rhs.score
        }
        let left = lhs.row.key
        let right = rhs.row.key
        return left.milliseconds != right.milliseconds ? left.milliseconds > right.milliseconds : left < right
    }
}
