import FabricCore
import FabricStore
import FabricTestScratchTesting
import Foundation
import Testing

@testable import FabricSearch
@testable import FabricSearchEngine

/// The walk behind "Most Relevant" and the pages after the first: R11 (the first page is the best of ALL matches),
/// R2 (Newest and Oldest list the same messages), R9 (a total, repeatable order), the stopping bound, filters
/// inside the index, and cursors across changes between pages.
@Suite(.scratchDirectory)
struct RankedWalkTests {
    @Test func theCodeIsRanksAnAdjacentOccurrenceAboveScatteredWords() throws {
        // Arrange
        let fixture = try ReaderFixture()
        let adjacent = try fixture.add("when the code is coding what we do is that we do the thing in the code", daysAgo: 1)
        let scattered = try fixture.add("the plan we need to review before changing any code today in this workspace is available", daysAgo: 0)

        // Act
        let words = try fixture.page(Q.words("the", "code", "is"))
        let phrase = try fixture.page(Q.all(Q.require(.phrase("the code is"))))

        // Assert
        #expect(words.keys == [adjacent, scattered])
        #expect(phrase.keys == [adjacent])
    }

    @Test func repeatedPhrasePositionsKeepTheSameClosenessAsTheExhaustiveWalk() {
        // Arrange
        var random = SplitMix(seed: 93)
        let mixed = (0..<100).map { _ in
            (0..<3).map { _ in
                (0..<18).map { _ in
                    let start = Int(random.next() % 32)
                    return WordSpan(start: start, end: start + Int(random.next() % 5))
                }
            }
        }
        let dense = (0..<3).map { term in (0..<4_000).map { WordSpan(start: 3 * $0 + term, end: 3 * $0 + term) } }

        // Act
        let measured = mixed.map { groups in
            (WordSpan.chain(groups, adjacent: true), WordSpan.chain(groups, adjacent: false), WordSpan.narrowestWindow(groups))
        }
        let start = ContinuousClock.now
        let exhaustive = Self.exhaustiveChain(dense, adjacent: true)
        let referenceTime = ContinuousClock.now - start
        let optimizedStart = ContinuousClock.now
        let ranked = WordSpan.chain(dense, adjacent: true)
        let optimizedTime = ContinuousClock.now - optimizedStart

        // Assert
        for (groups, answer) in zip(mixed, measured) {
            #expect(answer.0 == Self.exhaustiveChain(groups, adjacent: true))
            #expect(answer.1 == Self.exhaustiveChain(groups, adjacent: false))
            #expect(answer.2 == Self.exhaustiveWindow(groups))
        }
        #expect(ranked == exhaustive)
        print("dense phrase ranking: exhaustive \(referenceTime), indexed spans \(optimizedTime)")
    }

    private static func exhaustiveChain(_ groups: [[WordSpan]], adjacent: Bool) -> Int? {
        var starts = groups[0].map { Optional($0.start) }
        for index in 1..<groups.count {
            starts = groups[index].map { span in
                zip(groups[index - 1], starts).compactMap { before, first -> Int? in
                    let follows = adjacent ? span.start == before.end + 1 : span.start > before.end
                    return follows ? first : nil
                }.max()
            }
        }
        return zip(groups[groups.count - 1], starts).compactMap { span, start in start.map { span.end - $0 + 1 } }.min()
    }

    private static func exhaustiveWindow(_ groups: [[WordSpan]]) -> Int {
        let events = groups.enumerated().flatMap { group, spans in spans.map { (span: $0, group: group) } }
            .sorted { ($0.span.start, $0.span.end) < ($1.span.start, $1.span.end) }
        var best = Int.max
        for left in events.indices {
            var covered = Set<Int>()
            var end = events[left].span.end
            for right in left..<events.count {
                covered.insert(events[right].group)
                end = max(end, events[right].span.end)
                if covered.count == groups.count {
                    best = min(best, end - events[left].span.start + 1)
                    break
                }
            }
        }
        return best
    }

    @Test func filteredRelevanceKeepsAnOlderWinnerAndEveryLaterHit() throws {
        // Arrange
        let fixture = try ReaderFixture()
        let winner = try fixture.add("budget pinned", daysAgo: 0.4, kinds: [.pin])
        try fixture.file.transaction {
            for index in 0..<280 {
                try fixture.add("budget \(index)", daysAgo: Double(index) / 1_000)
            }
            try fixture.add("budget outside the room", daysAgo: 0, room: ReaderFixture.other, kinds: [.pin])
            try fixture.add("budget outside the date range", daysAgo: 3, kinds: [.pin])
        }
        let query = Q.all(Q.require(.term("budget", beginning: false)), Q.require(.conversation([ReaderFixture.quiet])),
                          Q.any(.sender(ReaderFixture.ann), .sender(ReaderFixture.bob)),
                          Q.require(.time(notBefore: ReaderFixture.ago(days: 1), before: nil)))
        let engine = try fixture.engine(query)
        let plan = try #require(MatchPlan(engine))
        let every = try fixture.file.matches(MatchProbe(plan: plan, lowest: try #require(engine.keys?.lower),
                                                         highest: SearchDocKey(rawValue: .max), newestFirst: true, limit: 1_000)).rows
        let ranking = RelevanceRanking(plan: plan, use: ReaderFixture.noUse, rankedAt: ReaderFixture.now)
        let expected = every.map { (score: ranking.score($0), whole: ranking.isWhole($0), key: $0.key) }
            .sorted(by: ReaderFixture.ranksBefore).map(\.key)

        // Act
        let pages = try fixture.allPages(query, pageSize: 19)

        // Assert
        #expect(pages.first?.keys.first == winner)
        #expect(pages.flatMap(\.keys) == expected)
        #expect(expected.count == 281)
        #expect(pages.last?.next == nil)
    }

    /// R11: one perfect match three years old (this person's own pinned message in a used conversation, the two
    /// words adjacent) against a thousand weak ones from the last month (an inflection, the words in order within
    /// eight). It scores 9 + 6 + 3 + 1 + 1 − 10 = 10 against 7 + 4 − 1.02 = 9.98 for the newest weak one, so it is
    /// first only if the walk reaches it behind all thousand. Mistake caught: ranking only the newest matches, or a
    /// walk that ends with its batches before the oldest match.
    @Test func aPerfectOldMatchBeatsAThousandNewerWeakOnes() throws {
        // Arrange
        let fixture = try ReaderFixture()
        try fixture.add("release notes", daysAgo: 1_100, room: ReaderFixture.daily, sender: ReaderFixture.me, kinds: [.pin])
        try fixture.file.transaction {
            for index in 0..<1_000 {
                try fixture.add("released the notes \(index)", daysAgo: 30 - Double(index) * 0.029)
            }
        }
        try fixture.add("released notes", daysAgo: 1_100.5)

        // Act
        let page = try fixture.page(Q.words("release", "notes"), use: ReaderFixture.someUse)

        // Assert
        #expect(page.texts.first == "release notes")
        #expect(page.hits.count == 30)
        #expect(page.work.matchesScored == 1_002)
        #expect(page.ranked == .everyMatch)
    }

    /// The bound: the page equals the best of every match ranked with no bound at all, and the walk stops before
    /// the oldest match. Mistake caught: a bound that stops while an older match could still win (a ceiling one
    /// point low), or one that never stops.
    @Test func theBoundStopsEarlyAndLosesNothing() throws {
        // Arrange
        let fixture = try ReaderFixture()
        var generator = SplitMix(seed: 1116)
        let rooms = [ReaderFixture.daily, ReaderFixture.quiet, ReaderFixture.other]
        let people = [ReaderFixture.me, ReaderFixture.ann, ReaderFixture.bob, ReaderFixture.cat]
        let texts = ["budget plan", "budgeting plan", "the budget for the plan", "plan budget", "budget planning now"]
        try fixture.file.transaction {
            for index in 0..<3_000 {
                let days = Double(generator.next() % 1_000_000) / 1_000
                try fixture.add(
                    texts[Int(generator.next() % 5)] + " \(index)", daysAgo: days, room: rooms[Int(generator.next() % 3)],
                    sender: people[Int(generator.next() % 4)], kinds: generator.next() % 10 == 0 ? [.reaction] : [])
            }
        }
        let query = try fixture.engine(Q.words("budget", "plan"))
        let plan = try #require(MatchPlan(query))
        let ranking = RelevanceRanking(plan: plan, use: ReaderFixture.someUse, rankedAt: ReaderFixture.now)
        let every = try fixture.file.matches(
            MatchProbe(plan: plan, lowest: SearchDocKey(rawValue: 0), highest: SearchDocKey(rawValue: .max), newestFirst: true, limit: 10_000)).rows
        let best = every.map { (score: ranking.score($0), whole: ranking.isWhole($0), key: $0.key) }.sorted(by: ReaderFixture.ranksBefore)

        // Act
        let page = try fixture.page(Q.words("budget", "plan"), use: ReaderFixture.someUse)

        // Assert
        #expect(every.count == 3_000)
        #expect(page.keys == best.prefix(30).map(\.key))
        #expect(page.work.matchesScored < every.count)
    }

    /// The bound exactly at its edge: a page of one, today's inflection (7) against this person's own pinned word
    /// ten days old (9 + 1 + 1 − log2 11 = 7.54). At the old key a perfect match could still score 11 − 3.46, above
    /// 7, so the walk must go on and find it. Mistake caught: a ceiling one point low (a mark left out), which stops
    /// the walk at 6.54 and returns the weaker message.
    @Test func theBoundGoesOnWhileAnOlderMatchCanStillWin() throws {
        // Arrange
        let fixture = try ReaderFixture()
        try fixture.add("budget kept", daysAgo: 10, sender: ReaderFixture.me, kinds: [.pin])
        try fixture.add("budgeting today", daysAgo: 0)

        // Act
        let page = try fixture.page(Q.words("budget"), pageSize: 1)

        // Assert
        #expect(page.texts == ["budget kept"])
        #expect(page.hits.map(\.score) == [11 - log2(11)])
    }

    /// R2 and R9: the three orders list exactly the same messages; Newest and Oldest in key order; the same query
    /// twice gives the same list, page by page. Mistake caught: a sort that changes the set, or an order that is not
    /// total (two runs disagree on ties).
    @Test func everyOrderListsTheSameMessagesAndRepeats() throws {
        // Arrange
        let fixture = try ReaderFixture()
        for index in 0..<95 {
            try fixture.add(index % 3 == 0 ? "budget review \(index)" : "budgeting \(index)", daysAgo: Double(index % 40))
            try fixture.add("unrelated \(index)", daysAgo: Double(index % 40))
        }

        // Act
        let relevant = try fixture.allPages(Q.words("budget"), sort: .relevance, pageSize: 10, use: ReaderFixture.someUse)
        let again = try fixture.allPages(Q.words("budget"), sort: .relevance, pageSize: 10, use: ReaderFixture.someUse)
        let newest = try fixture.allPages(Q.words("budget"), sort: .newest, pageSize: 10)
        let oldest = try fixture.allPages(Q.words("budget"), sort: .oldest, pageSize: 10)

        // Assert
        let relevantKeys = relevant.flatMap(\.keys)
        #expect(relevantKeys.count == 95)
        #expect(Set(relevantKeys).count == 95)
        #expect(Set(newest.flatMap(\.keys)) == Set(relevantKeys))
        #expect(newest.flatMap(\.keys) == ReaderFixture.newestListing(relevantKeys))
        #expect(oldest.flatMap(\.keys) == relevantKeys.sorted())
        #expect(again.map(\.keys) == relevant.map(\.keys))
    }

    /// Filters are inside the index: a page of `from:` holds only that sender's messages, all of them, and the walk
    /// scores only theirs even when a thousand newer matches from others come first. Mistake caught: a filter
    /// applied after the walk, which scores the thousand and fills the page short.
    @Test func filtersIntersectInsideTheIndex() throws {
        // Arrange
        let fixture = try ReaderFixture()
        try fixture.file.transaction {
            for index in 0..<1_000 {
                try fixture.add("budget \(index)", daysAgo: Double(index) * 0.01, sender: ReaderFixture.bob)
            }
        }
        for index in 0..<40 {
            try fixture.add("budget from ann \(index)", daysAgo: 20 + Double(index), sender: ReaderFixture.ann)
        }

        // Act
        let page = try fixture.page(Q.all(Q.require(.term("budget", beginning: false)), Q.require(.sender(ReaderFixture.ann))))

        // Assert
        #expect(page.hits.count == 30)
        #expect(page.hits.allSatisfy { $0.record.sender == ReaderFixture.ann })
        #expect(page.work.matchesScored <= 40)
    }

    /// Each filter alone and together: `in:` two conversations, `has:link`, `is:thread`, `with:` (a direct
    /// conversation or a thread the person wrote in), dates, `-word`, `-from:`, and a phrase. Mistake caught: a
    /// filter dropped or inverted.
    @Test func eachFilterAloneAndCombined() throws {
        // Arrange
        let root = TestIDs.event("root")
        let direct = TestIDs.room("direct")
        let fixture = try ReaderFixture(with: FixedWith(direct: [ReaderFixture.cat: [direct]], threads: [ReaderFixture.cat: [root]]))
        try fixture.add("plan a", daysAgo: 1, room: ReaderFixture.daily)
        try fixture.add("plan b link", daysAgo: 2, room: ReaderFixture.quiet, kinds: [.link])
        try fixture.add("plan c", daysAgo: 3, room: ReaderFixture.other, kinds: [.thread], thread: root)
        try fixture.add("plan d draft", daysAgo: 4, room: direct, sender: ReaderFixture.cat)
        try fixture.add("plan e", daysAgo: 40, room: ReaderFixture.daily, sender: ReaderFixture.ann)
        try fixture.add("the plan review", daysAgo: 5, room: ReaderFixture.daily)
        let plan = Q.require(.term("plan", beginning: false))
        let page = { (requirements: [QueryRequirement]) throws -> Set<String> in
            Set(try fixture.page(StructuredQuery(requirements: [plan] + requirements), sort: .newest).texts)
        }

        // Act
        let inTwo = try page([Q.require(.conversation([ReaderFixture.daily, ReaderFixture.quiet]))])
        let links = try page([Q.require(.has(.link))])
        let threads = try page([Q.require(.inThread)])
        let with = try page([Q.require(.with(ReaderFixture.cat))])
        let lastWeek = try page([Q.require(.time(notBefore: ReaderFixture.ago(days: 7), before: nil))])
        let notDraft = try page([Q.require(.term("draft", beginning: false), excluded: true)])
        let notBob = try page([Q.require(.sender(ReaderFixture.bob), excluded: true)])
        let combined = try page([
            Q.require(.conversation([ReaderFixture.daily])), Q.require(.time(notBefore: ReaderFixture.ago(days: 7), before: nil)),
            Q.require(.sender(ReaderFixture.ann), excluded: true),
        ])
        let phrase = try fixture.page(Q.all(Q.require(.phrase("plan review"))), sort: .newest).texts

        // Assert
        #expect(inTwo == ["plan a", "plan b link", "plan e", "the plan review"])
        #expect(links == ["plan b link"])
        #expect(threads == ["plan c"])
        #expect(with == ["plan c", "plan d draft"])
        #expect(lastWeek == ["plan a", "plan b link", "plan c", "plan d draft", "the plan review"])
        #expect(notDraft == ["plan a", "plan b link", "plan c", "plan e", "the plan review"])
        #expect(notBob == ["plan d draft", "plan e"])
        #expect(combined == ["plan a", "the plan review"])
        #expect(phrase == ["the plan review"])
    }

    /// Paging while the index changes: between pages a strong new match arrives, a shown match is edited to score
    /// lower, an unshown one is edited to score higher, and an unshown one is deleted. No message is shown twice,
    /// and every message that matched throughout is shown. Mistake caught: a cursor by position in score order,
    /// which skips the message edited upward and repeats the one edited downward.
    @Test func rankedPagesNeverRepeatOrSkipAcrossChanges() throws {
        // Arrange
        let fixture = try ReaderFixture()
        var keys: [SearchDocKey] = []
        for index in 0..<40 {
            keys.append(try fixture.add(index.isMultiple(of: 2) ? "budget \(index)" : "budgeting \(index)", daysAgo: Double(index)))
        }
        let pages = try fixture.allPages(Q.words("budget"), pageSize: 6) { round in
            guard round == 1 else {
                return
            }
            try fixture.add("budget brand new", daysAgo: 0)
            let shown = try #require(try fixture.file.record(keys[0]))
            try fixture.file.write(Self.edited(shown, to: "budgeting 0 rewritten"))
            let unshown = try #require(try fixture.file.record(keys[3]))
            try fixture.file.write(Self.edited(unshown, to: "budget 3 rewritten"))
            try fixture.file.remove(keys[37])
        }

        // Act
        let shown = pages.flatMap(\.keys)

        // Assert
        #expect(shown.count == Set(shown).count)
        #expect(Set(keys).subtracting([keys[37]]).isSubset(of: Set(shown)))
        #expect(!shown.contains(keys[37]))
    }

    /// Newest pages by key while messages arrive above and below the cursor and one below is deleted: nothing is
    /// repeated, everything older than the cursor that still matches is listed. Mistake caught: a cursor that
    /// counts hits (an offset), which repeats on an insert.
    @Test func keyPagesNeverRepeatOrSkipAcrossChanges() throws {
        // Arrange
        let fixture = try ReaderFixture()
        var keys: [SearchDocKey] = []
        for index in 0..<20 {
            keys.append(try fixture.add("budget \(index)", daysAgo: Double(index)))
        }
        var older: SearchDocKey?
        let pages = try fixture.allPages(Q.words("budget"), sort: .newest, pageSize: 5) { round in
            guard round == 1 else {
                return
            }
            try fixture.add("budget newest", daysAgo: 0)
            older = try fixture.add("budget older", daysAgo: 30)
            try fixture.file.remove(keys[15])
        }

        // Act
        let shown = pages.flatMap(\.keys)

        // Assert
        #expect(shown.count == Set(shown).count)
        #expect(shown == shown.sorted(by: >))
        #expect(shown == keys.filter { $0 != keys[15] } + [try #require(older)])
    }

    /// Every page of a query reads the index as of its first page's moment: under Oldest a message that arrives
    /// after the first page is not added to the last one, and under Most Relevant a strong newer one is not added
    /// either (a new search finds both). Mistake caught: later pages reading the index as it is now.
    @Test func laterPagesLeaveOutWhatArrivedAfterTheFirst() throws {
        // Arrange
        let fixture = try ReaderFixture()
        for index in 0..<12 {
            try fixture.add("budget \(index)", daysAgo: 1 + Double(index))
        }
        let firstMoment = ReaderFixture.now - ReaderFixture.day / 2
        let oldestFirst = try fixture.page(Q.words("budget"), sort: .oldest, pageSize: 5, now: firstMoment)
        let relevantFirst = try fixture.page(Q.words("budget"), pageSize: 5, now: firstMoment)
        let arrived = try fixture.add("budget arrived later", daysAgo: 0)

        // Act
        var oldest = oldestFirst.keys
        var cursor = oldestFirst.next
        while let next = cursor {
            let page = try fixture.page(Q.words("budget"), sort: .oldest, cursor: next, pageSize: 5)
            oldest += page.keys
            cursor = page.next
        }
        let relevantSecond = try fixture.page(Q.words("budget"), cursor: relevantFirst.next, pageSize: 5)

        // Assert
        #expect(oldest.count == 12)
        #expect(!oldest.contains(arrived))
        #expect(!relevantSecond.keys.contains(arrived))
    }

    /// `record` with new text, as an edit re-indexes it under its key.
    private static func edited(_ record: SearchRecord, to text: String) -> SearchRecord {
        SearchRecord(
            key: record.key, event: record.event, room: record.room, sender: record.sender, threadRoot: record.threadRoot,
            kinds: record.kinds, contentVersion: [2], text: UserText(text))
    }
}

/// A small seeded generator, so a corpus is the same on every run.
struct SplitMix {
    /// The state.
    private var state: UInt64

    /// A generator from `seed`.
    init(seed: UInt64) {
        state = seed
    }

    /// The next value.
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var value = state
        value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
        value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
        return value ^ (value >> 31)
    }
}
