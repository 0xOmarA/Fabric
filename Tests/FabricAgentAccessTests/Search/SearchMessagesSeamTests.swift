import FabricCore
import FabricJSON
import FabricMCP
import FabricSearch
import FabricStore
import Testing

@testable import FabricAgentAccess

/// `search_messages` over the search seam (`docs/research/search-spec-proposal.md#the-search-engine-contract`): what the tool says when the answering engine
/// cannot count or cannot run a clause, and how it pages when the result budget stops a page before the seam's own end.
struct SearchMessagesSeamTests {
    /// `count` messages in one room holding "budget", each `length` repetitions of `filler` long.
    private static func world(count: Int, filler: String = "", length: Int = 0, counts: Bool = true, refuses: SearchUnsupported? = nil) throws
        -> StandInSearch
    {
        let room = try SearchWorld.room("plain")
        let padding = String(repeating: filler, count: length)
        return StandInSearch(
            me: AccessWorld.alice, people: try SearchWorld.people(), rooms: [StandInRoom(room, "Planning")],
            messages: try (0..<count).map { index in
                try SearchWorld.message("m\(index)", in: room, "\(padding) budget item \(index) \(padding)", second: Int64(index))
            }, counts: counts, refuses: refuses)
    }

    /// The event IDs of a result's results.
    private static func events(_ outcome: CallOutcome) -> [String] {
        (outcome.structured?[member: "results"]?.elements ?? []).compactMap { $0[member: "message"]?[member: "id"]?.text }
    }

    /// An engine that cannot count (today's index) gives no `total`, never a number it does not know; one that can gives
    /// it. Mistake it catches: a total made up when the seam's counts answer nil.
    @Test func totalIsAbsentWhileTheEngineCannotCount() async throws {
        // Arrange
        let uncounted = try SearchWorld.server(try Self.world(count: 3, counts: false))
        let counted = try SearchWorld.server(try Self.world(count: 3, counts: true))

        // Act
        let without = try await SearchWorld.search(uncounted, #"{"query":"budget","server":"never"}"#)
        let with = try await SearchWorld.search(counted, #"{"query":"budget","server":"never"}"#)

        // Assert
        #expect(Self.events(without).count == 3)
        #expect(without.structured?[member: "summary"]?[member: "total"] == nil)
        #expect(with.structured?[member: "summary"]?[member: "total"]?[member: "count"]?.integer == 3)
    }

    /// A clause the answering engine cannot run (Q6, the seam's `unsupported`) is a valid query: no results, a note
    /// naming the clause, never an error. Mistake it catches: the seam's refusal answered as `search_unavailable`.
    @Test func clauseTheEngineCannotRunIsANoteWithNoResults() async throws {
        // Arrange
        let server = try SearchWorld.server(try Self.world(count: 3, refuses: .mentions))

        // Act
        let outcome = try await SearchWorld.search(server, #"{"query":"budget mentions:me","server":"never"}"#)

        // Assert
        #expect(outcome.errorCode == nil)
        #expect(Self.events(outcome).isEmpty)
        let notes = outcome.structured?[member: "summary"]?[member: "understood"]?[member: "notes"]?.elements ?? []
        #expect(notes.contains { $0[member: "code"]?.text == "not_supported_yet" && $0[member: "text"]?.text == "mentions:" })
    }

    /// A conversation holding only what sync brought (spec C4, "History not downloaded") is listed as not downloaded,
    /// with the time it was searched back to; one holding nothing above its newest hole is not downloaded with no time.
    /// Mistake it catches: the new reach read as complete, or its date dropped.
    @Test func historyOnlySyncBroughtIsNotDownloadedWithItsDate() async throws {
        // Arrange
        let synced = try SearchWorld.room("synced")
        let empty = try SearchWorld.room("empty")
        let standIn = StandInSearch(
            me: AccessWorld.alice, people: try SearchWorld.people(),
            rooms: [StandInRoom(synced, "Synced", history: .notDownloaded), StandInRoom(empty, "Empty", history: .nothing)],
            messages: [try SearchWorld.message("s1", in: synced, "budget", second: 1)])
        let server = try SearchWorld.server(standIn)

        // Act
        let outcome = try await SearchWorld.search(server, #"{"query":"budget","server":"never"}"#)

        // Assert
        let incomplete = outcome.structured?[member: "summary"]?[member: "coverage"]?[member: "incomplete"]?.elements ?? []
        let byRoom = Dictionary(incomplete.compactMap { entry in entry[member: "conversation"]?[member: "id"]?.text.map { ($0, entry) } }) { first, _ in first }
        #expect(byRoom[synced.rawValue]?[member: "history"]?.text == "not_downloaded")
        #expect(byRoom[synced.rawValue]?[member: "searched_back_to"]?.integer == 1_700_000_000_000)
        #expect(byRoom[empty.rawValue]?[member: "history"]?.text == "not_downloaded")
        #expect(byRoom[empty.rawValue]?[member: "searched_back_to"] == nil)
    }

    /// Paging long results with context, each page stopped by the result budget before the seam's own end: every match
    /// comes once, in order, with no gap, and no message is read that a page did not return. The tool asks the seam
    /// again for a page ending at its last kept hit, so the cursor it seals is exactly there. Mistake it catches: the
    /// seam's cursor after the whole page sealed when the budget stopped it earlier (the rest of that page is lost).
    @Test func budgetStoppedPagesLoseNothingAndReadNothingExtra() async throws {
        // Arrange
        let standIn = try Self.world(count: 30, filler: "lorem ipsum dolor ", length: 130)
        let server = try SearchWorld.server(standIn)
        var seen: [String] = []
        var cursor: String?
        var pages = 0

        // Act
        repeat {
            let arguments =
                cursor.map { #"{"query":"budget","limit":50,"context":2,"server":"never","cursor":"\#($0)"}"# }
                ?? #"{"query":"budget","limit":50,"context":2,"server":"never"}"#
            let page = try await SearchWorld.search(server, arguments)
            seen += Self.events(page)
            cursor = page.structured?[member: "next_cursor"]?.text
            pages += 1
        } while cursor != nil && pages < 40

        // Assert
        #expect(pages > 1)
        #expect(seen == (0..<30).reversed().map { "$m\($0)" })
        #expect(standIn.log.messagesRead.map(\.rawValue).sorted() == seen.sorted())
    }
}
