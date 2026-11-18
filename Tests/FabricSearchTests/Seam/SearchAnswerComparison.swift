import FabricCore
import FabricSearch
import FabricStore
import Testing

/// The comparison that must pass before any scope turns to the search file in a test copy (the lead's rule of
/// 2026-11-17 14:13; `docs/research/search-spec-proposal.md#the-search-engine-contract`): a file built by the move answers every question, under
/// every sort, with the same messages in the same order as a file written live from the same store, compared on the
/// messages the store still holds (a file written live also keeps the records of messages evicted since, which a
/// moved file cannot have). It walks every page of each answer, so a difference on a later page counts.
///
/// ```swift
/// let differences = try await SearchAnswerComparison.differences(of: questions, live: live, moved: moved, held: held)
/// #expect(differences == [])
/// ```
enum SearchAnswerComparison {
    /// One difference between the two files' answers to one question under one sort.
    struct Difference: Equatable, CustomStringConvertible {
        /// The question.
        let text: String
        /// The sort.
        let sort: SearchSort
        /// The held messages the live file answered, in order.
        let live: [EventId]
        /// The held messages the moved file answered, in order.
        let moved: [EventId]

        /// The question, the sort, and what each file lacks.
        var description: String {
            let missing = live.filter { !moved.contains($0) }.map(\.rawValue)
            let extra = moved.filter { !live.contains($0) }.map(\.rawValue)
            return "\"\(text)\" \(sort): moved lacks \(missing), moved adds \(extra)\(missing.isEmpty && extra.isEmpty ? ", order differs" : "")"
        }
    }

    /// Every difference between `live`'s and `moved`'s answers to `questions` under each of `sorts`, on `held`.
    static func differences(
        of questions: [String], sorts: [SearchSort] = SearchSort.allCases, live: any MessageSearchPaging, moved: any MessageSearchPaging,
        held: Set<EventId>
    ) async throws -> [Difference] {
        var differences: [Difference] = []
        var sequence: UInt64 = 0
        for text in questions {
            for sort in sorts {
                sequence += 1
                let fromLive = try await everyHit(text, sort: sort, of: live, sequence: sequence).filter(held.contains)
                let fromMoved = try await everyHit(text, sort: sort, of: moved, sequence: sequence).filter(held.contains)
                if fromLive != fromMoved {
                    differences.append(Difference(text: text, sort: sort, live: fromLive, moved: fromMoved))
                }
            }
        }
        return differences
    }

    /// Every hit of `text` under `sort` from `pager`, page after page.
    static func everyHit(_ text: String, sort: SearchSort, of pager: any MessageSearchPaging, sequence: UInt64) async throws -> [EventId] {
        var after: MessagePageCursor?
        var hits: [EventId] = []
        repeat {
            let request = MessagePageRequest(
                typed: UserText(text), query: StructuredQuery(requirements: []), sort: sort, scope: .account, visible: .everything, after: after,
                sequence: sequence)
            guard case .page(let answer) = try await pager.page(request) else {
                throw SearchStoreError.superseded
            }
            hits += answer.hits.map(\.event)
            after = answer.next
        } while after != nil
        return hits
    }
}

/// The comparison itself: it finds a held message one file lacks on a later page, an order that differs, and a sort
/// that differs; it ignores a message the store no longer holds.
struct SearchAnswerComparisonTests {
    /// Two files that answer alike, apart from a message evicted since, have no difference.
    @Test func filesAnsweringAlikeOnHeldMessagesHaveNoDifference() async throws {
        // Arrange
        let held = (0..<70).map { TestIDs.event("held-\($0)") }
        let evicted = TestIDs.event("evicted")
        let live = ListPager(events: held + [evicted])
        let moved = ListPager(events: held)

        // Act
        let differences = try await SearchAnswerComparison.differences(of: ["pricing", "plan"], live: live, moved: moved, held: Set(held))

        // Assert
        #expect(differences == [])
    }

    /// A held message missing from a later page of the moved file's answer, and two messages in another order, are
    /// each named with the question and the sort.
    @Test func aMissingMessageAndAnotherOrderAreNamed() async throws {
        // Arrange
        let held = (0..<70).map { TestIDs.event("held-\($0)") }
        let live = ListPager(events: held)
        let lacking = ListPager(events: held.filter { $0 != held[65] })
        var swapped = held
        swapped.swapAt(40, 41)
        let reordered = ListPager(events: swapped)

        // Act
        let missing = try await SearchAnswerComparison.differences(of: ["pricing"], sorts: [.newest], live: live, moved: lacking, held: Set(held))
        let order = try await SearchAnswerComparison.differences(of: ["pricing"], sorts: [.relevance], live: live, moved: reordered, held: Set(held))

        // Assert
        #expect(missing.map(\.description) == ["\"pricing\" newest: moved lacks [\"$held-65\"], moved adds []"])
        #expect(order.map(\.description) == ["\"pricing\" relevance: moved lacks [], moved adds [], order differs"])
    }
}

/// A pager answering every question with the same list, 30 at a time.
struct ListPager: MessageSearchPaging {
    /// The list.
    let events: [EventId]

    /// No counts.
    func counts(_ request: MessagePageRequest) async throws(SearchFailure) -> MessagePageCounts? { nil }

    /// The page at the cursor's offset.
    func page(_ request: MessagePageRequest) async throws(SearchFailure) -> MessagePageOutcome {
        let start = request.after.map { Int($0.token.first ?? 0) } ?? 0
        let end = min(start + 30, events.count)
        let moment = MessagePageMoment(file: [1], mark: 0)
        let next = end < events.count ? MessagePageCursor(engine: .searchFile, snapshot: moment, token: [UInt8(end)]) : nil
        let hits = events[start..<end].map { event in
            MessagePageHit(
                event: event, room: TestIDs.room("list"), sender: nil, threadRoot: nil, kinds: [], text: UserText("pricing"),
                key: StandInFileSearch.key(0), score: nil, marks: .spans([]), standing: .current)
        }
        return .page(
            MessagePageAnswer(
                answeredBy: .searchFile, sort: request.sort, hits: hits, next: next, snapshot: moment, ranked: .everyMatch,
                coverage: SearchCoverageReport(searched: 1, incomplete: [], preparing: nil), withheld: 0,
                work: MessagePageWork(statementSteps: 0, pageRequests: 0, matchesExamined: 0)))
    }
}
