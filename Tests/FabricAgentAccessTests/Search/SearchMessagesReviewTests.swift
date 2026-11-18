import FabricCore
import FabricJSON
import FabricMCP
import FabricSearch
import FabricStore
import Testing

@testable import FabricAgentAccess

/// The five findings of the spec author's review of `search_messages` (`.build/reviews/search-tool-for-programs.md`,
/// 2026-11-17 18:02), each held by a test that fails without its fix.
struct SearchMessagesReviewTests {
    /// Three messages holding "search" in one room whose older history is not on this Mac.
    private static func world(ranks: Bool = true, answer: ServerSearchAnswer = .searched) throws -> StandInSearch {
        let room = try SearchWorld.room("plain")
        return StandInSearch(
            me: AccessWorld.alice, people: try SearchWorld.people(), rooms: [StandInRoom(room, "Planning", history: .partial)],
            messages: try (0..<3).map { try SearchWorld.message("m\($0)", in: room, "search item \($0)", second: Int64($0)) }, serverAnswer: answer,
            ranks: ranks, corrections: ["seach": "search", "iteem": "item"])
    }

    /// The summary of a result.
    private static func summary(_ outcome: CallOutcome) -> JSONValue? {
        outcome.structured?[member: "summary"]
    }

    /// Finding 1: the answer states the order the results are in. An engine that cannot rank answers newest first when
    /// relevance was asked, and the summary says `newest`; one that ranks says `relevance`. Mistake it catches: the
    /// summary echoing the order asked.
    @Test func summaryStatesTheOrderGiven() async throws {
        // Arrange
        let unranked = try SearchWorld.server(try Self.world(ranks: false))
        let ranked = try SearchWorld.server(try Self.world(ranks: true))

        // Act
        let fromUnranked = try await SearchWorld.search(unranked, #"{"query":"search","sort":"relevance","server":"never"}"#)
        let fromRanked = try await SearchWorld.search(ranked, #"{"query":"search","sort":"relevance","server":"never"}"#)

        // Assert
        #expect(Self.summary(fromUnranked)?[member: "sort"]?.text == "newest")
        #expect(Self.summary(fromRanked)?[member: "sort"]?.text == "relevance")
    }

    /// Finding 2: a query that finds nothing as typed answers with the corrected query's results and says so in
    /// `understood.corrected`; the next page keeps the correction; a query that finds something is never corrected.
    /// Mistake it catches: no correction asked when nothing was found.
    @Test func nothingFoundAnswersWithTheCorrection() async throws {
        // Arrange
        let server = try SearchWorld.server(try Self.world())

        // Act
        let first = try await SearchWorld.search(server, #"{"query":"seach","limit":2,"server":"never"}"#)
        let cursor = try #require(first.structured?[member: "next_cursor"]?.text)
        let second = try await SearchWorld.search(server, #"{"query":"seach","limit":2,"server":"never","cursor":"\#(cursor)"}"#)
        let typedRight = try await SearchWorld.search(server, #"{"query":"search","server":"never"}"#)

        // Assert
        let corrected = Self.summary(first)?[member: "understood"]?[member: "corrected"]
        #expect(corrected?[member: "from"]?.text == "seach")
        #expect(corrected?[member: "to"]?.text == "search")
        #expect(first.structured?[member: "results"]?.elements.count == 2)
        #expect(second.structured?[member: "results"]?.elements.count == 1)
        #expect(Self.summary(second)?[member: "understood"]?[member: "corrected"]?[member: "to"]?.text == "search")
        #expect(Self.summary(typedRight)?[member: "understood"]?[member: "corrected"] == nil)
    }

    /// Which words are corrected is spelling help's (T1, T8, SP7): a query holding a phrase asks no correction, a word
    /// under five letters is never asked, and every word corrected is named, in typed order, on this page and the next.
    /// Mistake it catches: the tool choosing the words itself, or naming only the first word it corrected.
    @Test func spellingHelpChoosesTheWordsAndEveryCorrectedWordIsNamed() async throws {
        // Arrange
        let standIn = try Self.world()
        let server = try SearchWorld.server(standIn)

        // Act
        let phrase = try await SearchWorld.search(server, "{\"query\":\"seach \\\"item 9\\\"\",\"server\":\"never\"}")
        let short = try await SearchWorld.search(server, #"{"query":"seach itm","server":"never"}"#)
        let both = try await SearchWorld.search(server, #"{"query":"seach iteem","limit":2,"server":"never"}"#)
        let cursor = try #require(both.structured?[member: "next_cursor"]?.text)
        let next = try await SearchWorld.search(server, #"{"query":"seach iteem","limit":2,"server":"never","cursor":"\#(cursor)"}"#)

        // Assert
        #expect(standIn.log.correctionsAsked == [["seach"], ["seach", "iteem"]])
        #expect(Self.summary(phrase)?[member: "understood"]?[member: "corrected"] == nil)
        #expect(Self.summary(short)?[member: "understood"]?[member: "corrected"] == nil)
        let corrected = Self.summary(both)?[member: "understood"]?[member: "corrected"]
        #expect(corrected?[member: "from"]?.text == "seach iteem")
        #expect(corrected?[member: "to"]?.text == "search item")
        #expect(both.structured?[member: "results"]?.elements.count == 2)
        #expect(next.structured?[member: "results"]?.elements.count == 1)
        #expect(Self.summary(next)?[member: "understood"]?[member: "corrected"]?[member: "to"]?.text == "search item")
    }

    /// Finding 4, spec C2 (`search-spec-c2`): a conversation whose only gap is unencrypted history counts as searched
    /// once the server answered for it, so coverage is complete; when the server failed it stays listed. Mistake it
    /// catches: coverage built from the incomplete conversations whatever the server did.
    @Test func serverSearchedGapCountsAsSearched() async throws {
        // Arrange
        let answered = try SearchWorld.server(try Self.world(answer: .searched))
        let failed = try SearchWorld.server(try Self.world(answer: .failed))

        // Act
        let searched = try await SearchWorld.search(answered, #"{"query":"search"}"#)
        let notSearched = try await SearchWorld.search(failed, #"{"query":"search"}"#)

        // Assert
        #expect(Self.summary(searched)?[member: "coverage"]?[member: "complete"] == .bool(true))
        #expect(Self.summary(searched)?[member: "coverage"]?[member: "incomplete"]?.elements.isEmpty == true)
        #expect(Self.summary(notSearched)?[member: "coverage"]?[member: "complete"] == .bool(false))
        #expect(Self.summary(notSearched)?[member: "coverage"]?[member: "incomplete_count"]?.integer == 1)
    }

    /// Finding 5: a composition with no search engine answers `search_unavailable`, which a program may retry, never
    /// an internal fault. Mistake it catches: the default seam throwing `internal_fault`.
    @Test func noEngineIsSearchUnavailable() async throws {
        // Arrange
        let server = CommandWorld().server(
            try SearchWorld.catalog(), standings: ["approved": AccessWorld.aliceAndBob],
            facts: FixedFacts(accounts: [AccessWorld.aliceKey: AccessWorld.member(), AccessWorld.bobKey: AccessWorld.member()], rooms: [:]))

        // Act
        let outcome = try await SearchWorld.search(server, #"{"account":"@alice:example.org","query":"search"}"#)

        // Assert
        #expect(outcome.errorCode == "search_unavailable")
        #expect(outcome.errorMember("retryable") == .bool(true))
    }

    /// Programs review row 8, decided 2026-11-17: a `from` or `mentions` person no conversation of the account has is
    /// `person_not_found` from what this Mac knows, and no profile is read from any server, for a stranger or for
    /// someone the account knows. Mistake it catches: the profile read put back to decide `person_not_found`.
    @Test func strangerIsNotFoundWithoutAProfileRead() async throws {
        // Arrange
        let standIn = try Self.world()
        let server = try SearchWorld.server(standIn)

        // Act
        let stranger = try await SearchWorld.search(server, #"{"query":"search","from":["@stranger:other.org"],"server":"never"}"#)
        let mentioned = try await SearchWorld.search(server, #"{"query":"search","mentions":["@stranger:other.org"],"server":"never"}"#)
        let known = try await SearchWorld.search(server, #"{"query":"search","from":["@bob:example.org"],"server":"never"}"#)

        // Assert
        #expect(stranger.errorCode == "person_not_found")
        #expect(mentioned.errorCode == "person_not_found")
        #expect(known.structured?[member: "results"]?.elements.count == 3)
        #expect(standIn.log.profileReads.isEmpty)
    }
}
