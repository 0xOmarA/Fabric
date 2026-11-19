import FabricCore
import FabricJSON
import FabricMCP
import FabricSearch
import Testing

@testable import FabricAgentAccess

/// `search_messages`' pages (agent access 5.10, 7.1, 15.17; the lead's rule 5): a page stops before the result budget
/// and holds at least one result; a cursor is sealed with the query, filters, sort, account and the first page's
/// snapshot, and is refused for anything else; later pages hold no repeats and no gaps, and nothing that arrived
/// after the first page.
struct SearchMessagesPagingTests {
    /// `count` messages in one room, each holding "budget" and `filler` repeated `length` times.
    private static func world(count: Int, filler: String = "", length: Int = 0) throws -> StandInSearch {
        let room = try SearchWorld.room("plain")
        let padding = String(repeating: filler, count: length)
        return StandInSearch(
            me: AccessWorld.alice, people: try SearchWorld.people(), rooms: [StandInRoom(room, "Planning")],
            messages: try (0..<count).map { index in
                try SearchWorld.message("m\(index)", in: room, "\(padding) budget item \(index) \(padding)", second: Int64(index))
            })
    }

    /// The event IDs of a result's results.
    private static func events(_ outcome: CallOutcome) -> [String] {
        (outcome.structured?[member: "results"]?.elements ?? []).compactMap { $0[member: "message"]?[member: "id"]?.text }
    }

    /// A page of 50 long results with five context messages each would pass 48,000 characters: it stops before the
    /// budget, keeps at least one result and gives a cursor; each result's text is an excerpt of at most 600
    /// characters, marked as cut, and each context message's at most 300. Mistake it catches: excerpts not cut.
    @Test func pageStopsBeforeTheResultBudget() async throws {
        // Arrange
        let server = try SearchWorld.server(try Self.world(count: 60, filler: "lorem ipsum dolor ", length: 130))

        // Act
        let outcome = try await SearchWorld.search(server, #"{"query":"budget","limit":50,"context":5}"#)

        // Assert
        let results = Self.events(outcome)
        #expect(!results.isEmpty)
        #expect(results.count < 50)
        #expect(outcome.resultText.count <= 48_000)
        #expect(outcome.structured?[member: "next_cursor"]?.text != nil)
        let found = outcome.structured?[member: "results"]?.elements ?? []
        #expect(found.allSatisfy { ($0[member: "message"]?[member: "text"]?.text?.count ?? 0) <= 600 })
        #expect(found.allSatisfy { $0[member: "message"]?[member: "text_truncated"] == .bool(true) })
        let around = found.flatMap { ($0[member: "context"]?[member: "before"]?.elements ?? []) + ($0[member: "context"]?[member: "after"]?.elements ?? []) }
        #expect(!around.isEmpty)
        #expect(around.allSatisfy { ($0[member: "text"]?.text?.count ?? 0) <= 300 })
    }

    /// Paging with each page's cursor returns every match once, newest first, and a message that arrives after the
    /// first page is on no later page, the total staying the first page's. Mistake it catches: the cursor not
    /// carrying the first page's snapshot (the newcomer would appear, or shift the pages into a repeat).
    @Test func pagesHoldNoRepeatsNoGapsAndNothingNewer() async throws {
        // Arrange
        let standIn = try Self.world(count: 25)
        let server = try SearchWorld.server(standIn)
        var seen: [String] = []
        var cursor: String?
        var totals: [Int64] = []

        // Act
        repeat {
            let arguments = cursor.map { #"{"query":"budget","limit":7,"cursor":"\#($0)"}"# } ?? #"{"query":"budget","limit":7}"#
            let page = try await SearchWorld.search(server, arguments)
            seen += Self.events(page)
            totals.append(page.structured?[member: "summary"]?[member: "total"]?[member: "count"]?.integer ?? -1)
            cursor = page.structured?[member: "next_cursor"]?.text
            if seen.count == 7 {
                standIn.arrive(try SearchWorld.message("late", in: try SearchWorld.room("plain"), "budget arrived late", second: 99))
            }
        } while cursor != nil && seen.count < 100

        // Assert
        #expect(seen == (0..<25).reversed().map { "$m\($0)" })
        #expect(Set(totals) == [25])
    }

    /// A cursor is refused for another query, another sort and another account, each `cursor_invalid`. Mistake it
    /// catches: a cursor opened without its filters or account (a page of one search returned for another).
    @Test func cursorIsRefusedForAnythingElse() async throws {
        // Arrange
        let server = try SearchWorld.server(try Self.world(count: 5), withBob: true)
        let first = try await SearchWorld.search(server, #"{"account":"@alice:example.org","query":"budget","limit":2}"#)
        let cursor = try #require(first.structured?[member: "next_cursor"]?.text)

        // Act
        let otherQuery = try await SearchWorld.search(server, #"{"account":"@alice:example.org","query":"budget item","limit":2,"cursor":"\#(cursor)"}"#)
        let otherSort = try await SearchWorld.search(server, #"{"account":"@alice:example.org","query":"budget","sort":"oldest","limit":2,"cursor":"\#(cursor)"}"#)
        let otherAccount = try await SearchWorld.search(server, #"{"account":"@bob:example.org","query":"budget","limit":2,"cursor":"\#(cursor)"}"#)

        // Assert
        #expect(otherQuery.errorCode == "cursor_invalid")
        #expect(otherSort.errorCode == "cursor_invalid")
        #expect(otherAccount.errorCode == "cursor_invalid")
    }

    /// A cursor whose snapshot is gone (the index was rebuilt) is `cursor_expired`. Mistake it catches: a rebuilt
    /// index paged from an old position (repeats and gaps).
    @Test func cursorOfARebuiltIndexHasExpired() async throws {
        // Arrange
        let standIn = try Self.world(count: 5)
        let server = try SearchWorld.server(standIn)
        let first = try await SearchWorld.search(server, #"{"query":"budget","limit":2}"#)
        let cursor = try #require(first.structured?[member: "next_cursor"]?.text)
        standIn.rebuild()

        // Act
        let next = try await SearchWorld.search(server, #"{"query":"budget","limit":2,"cursor":"\#(cursor)"}"#)

        // Assert
        #expect(next.errorCode == "cursor_expired")
    }
}

/// `search_messages`' refused arguments (agent access 10.2, 15.17; the lead's rule 6): each is `invalid_argument`
/// with the path and the rule, before anything is read.
struct SearchMessagesArgumentTests {
    /// The world: one message.
    private static func standIn() throws -> StandInSearch {
        let room = try SearchWorld.room("plain")
        return StandInSearch(
            me: AccessWorld.alice, people: try SearchWorld.people(), rooms: [StandInRoom(room, "Planning")],
            messages: [try SearchWorld.message("m0", in: room, "budget", second: 0)])
    }

    /// Arguments the input table refuses, with the path and the rule each answers.
    static let refused: [(arguments: String, path: String, rule: String?)] = [
        (#"{}"#, "/query", nil),
        (#"{"query":""}"#, "/query", nil),
        (#"{"query":"   "}"#, "/query", nil),
        (#"{"query":"\#(String(repeating: "a", count: 501))"}"#, "/query", "length"),
        (#"{"query":"budget","limit":0}"#, "/limit", "range"),
        (#"{"query":"budget","limit":51}"#, "/limit", "range"),
        (#"{"query":"budget","context":6}"#, "/context", "range"),
        (#"{"query":"budget","context":-1}"#, "/context", "range"),
        (#"{"query":"budget","sort":"best"}"#, "/sort", "enum"),
        (#"{"query":"budget","server":"always"}"#, "/server", "enum"),
        (#"{"query":"budget","in_threads":"some"}"#, "/in_threads", "enum"),
        (#"{"query":"budget","has":["sparkles"]}"#, "/has/0", "enum"),
        (#"{"query":"budget","has":["link","file","image","video","audio","poll","location","pin","reaction","link"]}"#, "/has", "count"),
        (#"{"query":"budget","after":"yesterday"}"#, "/after", "pattern"),
        (#"{"query":"budget","before":"2026-13-01T00:00:00Z"}"#, "/before", "pattern"),
        (#"{"query":"budget","conversations":["general"]}"#, "/conversations/0", "pattern"),
        (#"{"query":"budget","from":["bob"]}"#, "/from/0", "pattern"),
        (#"{"query":"budget","colour":"red"}"#, "/colour", nil),
        (#"{"query":"budget","conversations":[]}"#, "/conversations", "count"),
        (#"{"query":"budget","from":[]}"#, "/from", "count"),
        (#"{"query":"budget","mentions":[]}"#, "/mentions", "count"),
        (
            "{\"query\":\"budget\",\"conversations\":[" + (0..<51).map { "\"!r\($0):example.org\"" }.joined(separator: ",") + "]}",
            "/conversations", "count"
        ),
        ("{\"query\":\"budget\",\"from\":[" + (0..<21).map { "\"@p\($0):example.org\"" }.joined(separator: ",") + "]}", "/from", "count"),
        ("{\"query\":\"budget\",\"mentions\":[" + (0..<21).map { "\"@p\($0):example.org\"" }.joined(separator: ",") + "]}", "/mentions", "count"),
    ]

    /// Each refused input is `invalid_argument` with its path, and its rule's name when the rule is one of the
    /// schema's, and the search never runs; an empty `conversations`, `from` or `mentions` list is refused, never
    /// widened to everything (review finding 3). Mistake it catches: the empty query with no filter run as a search of
    /// everything, an empty list allowed (and any rule of the input table left out).
    @Test(arguments: refused)
    func refusedArgumentIsInvalidWithPathAndRule(_ arguments: String, _ path: String, _ rule: String?) async throws {
        // Arrange
        let standIn = try Self.standIn()
        let server = try SearchWorld.server(standIn)

        // Act
        let outcome = try await SearchWorld.search(server, arguments)

        // Assert
        #expect(outcome.errorCode == "invalid_argument")
        #expect(outcome.errorMember("path") == .string(path))
        if let rule {
            #expect(outcome.body?.content.first == .text("invalid_argument: The argument at \(path) breaks the rule \(rule). Fix it and call again."))
        }
        #expect(standIn.log.pages.isEmpty)
    }

    /// A structured filter alone, with no query, is a search. Mistake it catches: the empty query refused even with a
    /// filter (the table allows it).
    @Test func filterWithoutQueryIsASearch() async throws {
        // Arrange
        let server = try SearchWorld.server(try Self.standIn())

        // Act
        let outcome = try await SearchWorld.search(server, #"{"from":["@bob:example.org"]}"#)

        // Assert
        #expect(outcome.structured?[member: "results"]?.elements.count == 1)
    }
}
