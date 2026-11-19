import FabricCore
import FabricJSON
import FabricMCP
import FabricSearch
import FabricStore
import Testing

@testable import FabricAgentAccess

/// `search_messages` and the grant's encrypted-conversations filter (agent access 4.10, 15.17; the lead's rule 1): a
/// conversation the grant hides is never named in results, context, matched words, `understood` candidates or the
/// coverage list, and never moves `total`; it is only counted in `excluded_encrypted_conversations`.
///
/// The first five tests run over a leaky stand-in that ignores the grant's filter, as a broken read below the tool
/// would, so they show the tool's own check of every conversation it names. The sixth runs over an honest one, since
/// only the read itself can keep a hidden conversation out of the count.
struct SearchMessagesAccessTests {
    /// The world: a plain room and a hidden encrypted one both holding "budget", three conversations named Standup of
    /// which one is encrypted.
    private static func world(leaky: Bool) throws -> StandInSearch {
        let plain = try SearchWorld.room("plain")
        let secret = try SearchWorld.room("secret")
        let standupA = try SearchWorld.room("standupa")
        return StandInSearch(
            me: AccessWorld.alice, people: try SearchWorld.people(),
            rooms: [
                StandInRoom(plain, "Planning"), StandInRoom(secret, "Secret Planning", encrypted: true, history: .partial, waitingForKeys: 3),
                StandInRoom(standupA, "Standup"), StandInRoom(try SearchWorld.room("standupb"), "Standup"),
                StandInRoom(try SearchWorld.room("standups"), "Standup", encrypted: true),
            ],
            messages: [
                try SearchWorld.message("p1", in: plain, "the budget for march", second: 1),
                try SearchWorld.message("p2", in: plain, "lunch plans", second: 2),
                try SearchWorld.message("x1", in: secret, "Budget zebrafish classified", second: 3),
                try SearchWorld.message("x2", in: secret, "classified notes", second: 4),
                try SearchWorld.message("p3", in: plain, "budget review done", second: 5),
                try SearchWorld.message("a1", in: standupA, "budget standup notes", second: 6),
            ],
            leaky: leaky)
    }

    /// The event IDs of a result's `results`.
    private static func events(_ outcome: CallOutcome) -> [String] {
        (outcome.structured?[member: "results"]?.elements ?? []).compactMap { $0[member: "message"]?[member: "id"]?.text }
    }

    /// Results: a hidden conversation's matching message is never a result, even when the read returns it. Mistake it
    /// catches: the tool keeping every hit the reader returns without its own check through the grant's resolver.
    @Test func hiddenConversationIsNeverAResult() async throws {
        // Arrange
        let server = try SearchWorld.server(try Self.world(leaky: true), rooms: .unencryptedOnly)

        // Act
        let outcome = try await SearchWorld.search(server, #"{"query":"budget"}"#)

        // Assert
        #expect(Self.events(outcome) == ["$a1", "$p3", "$p1"])
        #expect(!outcome.resultText.contains("!secret:example.org"))
        #expect(!outcome.resultText.contains("classified"))
    }

    /// Context: no context is read for, and no context message comes from, a hidden conversation. Mistake it catches:
    /// the tool reading context for every hit before checking its conversation.
    @Test func hiddenConversationGivesNoContext() async throws {
        // Arrange
        let standIn = try Self.world(leaky: true)
        let server = try SearchWorld.server(standIn, rooms: .unencryptedOnly)

        // Act
        let outcome = try await SearchWorld.search(server, #"{"query":"budget","context":2}"#)

        // Assert
        #expect(standIn.log.contexts.map(\.rawValue).sorted() == ["$a1", "$p1", "$p3"])
        #expect(outcome.structured != nil)
        #expect(!outcome.resultText.contains("classified"))
    }

    /// Matched words: the words a hidden message matched ("Budget", "zebrafish") are never listed. Mistake it catches:
    /// matched words taken from every hit the reader returned rather than from the results kept.
    @Test func hiddenConversationGivesNoMatchedWords() async throws {
        // Arrange
        let server = try SearchWorld.server(try Self.world(leaky: true), rooms: .unencryptedOnly)

        // Act
        let outcome = try await SearchWorld.search(server, #"{"query":"budget OR zebrafish"}"#)

        // Assert
        let words = (outcome.structured?[member: "results"]?.elements ?? []).flatMap { $0[member: "matched_words"]?.elements ?? [] }.compactMap(\.text)
        #expect(Set(words) == ["budget"])
    }

    /// Candidates: a name shared with a hidden conversation lists only the visible ones, and a name only a hidden
    /// conversation has is not found. Mistake it catches: the resolver's answer passed to `understood` unchecked.
    @Test func hiddenConversationIsNeverACandidate() async throws {
        // Arrange
        let server = try SearchWorld.server(try Self.world(leaky: true), rooms: .unencryptedOnly)

        // Act
        let shared = try await SearchWorld.search(server, #"{"query":"in:Standup budget"}"#)
        let hidden = try await SearchWorld.search(server, "{\"query\":\"in:\\\"Secret Planning\\\" budget\"}")

        // Assert
        let unresolved = shared.structured?[member: "summary"]?[member: "understood"]?[member: "unresolved"]?.elements ?? []
        #expect(unresolved.first?[member: "candidates"]?.elements.compactMap { $0[member: "id"]?.text } == ["!standupa:example.org", "!standupb:example.org"])
        #expect(!shared.resultText.contains("!standups:example.org"))
        let notFound = hidden.structured?[member: "summary"]?[member: "understood"]?[member: "unresolved"]?.elements.first
        #expect(notFound?[member: "reason"]?.text == "not_found")
        #expect(!hidden.resultText.contains("!secret:example.org"))
        #expect(Self.events(hidden).isEmpty)
    }

    /// Coverage: a hidden conversation whose history is partial and keys are missing is not in `incomplete` nor in
    /// `incomplete_count`. Mistake it catches: the coverage list passed on unchecked.
    @Test func hiddenConversationIsNotInTheCoverageList() async throws {
        // Arrange
        let server = try SearchWorld.server(try Self.world(leaky: true), rooms: .unencryptedOnly)

        // Act
        let outcome = try await SearchWorld.search(server, #"{"query":"budget"}"#)

        // Assert
        let coverage = outcome.structured?[member: "summary"]?[member: "coverage"]
        #expect(coverage?[member: "incomplete"]?.elements.isEmpty == true)
        #expect(coverage?[member: "incomplete_count"]?.integer == 0)
        #expect(coverage?[member: "complete"] == .bool(true))
    }

    /// Total and the count: under an honest read the total counts only visible matches, and the two hidden
    /// conversations are counted in `excluded_encrypted_conversations`. Mistake it catches: the tool asking the reader
    /// and the coverage with every room instead of the grant's filter.
    @Test func hiddenConversationDoesNotMoveTheTotalAndIsCounted() async throws {
        // Arrange
        let server = try SearchWorld.server(try Self.world(leaky: false), rooms: .unencryptedOnly)

        // Act
        let outcome = try await SearchWorld.search(server, #"{"query":"budget"}"#)

        // Assert
        let summary = outcome.structured?[member: "summary"]
        #expect(summary?[member: "total"]?[member: "count"]?.integer == 3)
        #expect(summary?[member: "coverage"]?[member: "excluded_encrypted_conversations"]?.integer == 2)
    }

    /// A deleted message and one whose text was replaced since it was indexed never show the text the store no longer
    /// holds, as a result, an excerpt or a matched word; the edited one shows its new text. A message the store evicted
    /// shows the text search keeps for it until a redaction removes it (the seam's kept text) (the lead's requirement
    /// of 2026-11-16). Mistake it catches: matched words or the excerpt taken from the index's text, or a hit kept whose
    /// message the store shows deleted.
    @Test func deletedAndReplacedTextNeverShowsAndAnEvictedMessageShowsItsKeptText() async throws {
        // Arrange
        let plain = try SearchWorld.room("plain")
        let standIn = StandInSearch(
            me: AccessWorld.alice, people: try SearchWorld.people(), rooms: [StandInRoom(plain, "Planning")],
            messages: [
                try SearchWorld.message("gone", in: plain, "budget deletedword", second: 1, stored: .deleted),
                try SearchWorld.message("edited", in: plain, "budget replacedword", second: 2, stored: .replaced("budget revised")),
                try SearchWorld.message("evicted", in: plain, "budget evictedword", second: 3, stored: .evicted),
            ])
        let server = try SearchWorld.server(standIn)

        // Act
        let outcome = try await SearchWorld.search(server, #"{"query":"budget replacedword"}"#)
        let broad = try await SearchWorld.search(server, #"{"query":"budget"}"#)

        // Assert
        #expect(Self.events(broad) == ["$evicted", "$edited"])
        let texts = (broad.structured?[member: "results"]?.elements ?? []).compactMap { $0[member: "message"]?[member: "text"]?.text }
        #expect(texts == ["budget evictedword", "budget revised"])
        #expect(!broad.resultText.contains("deletedword"))
        let words = (outcome.structured?[member: "results"]?.elements ?? []).flatMap { $0[member: "matched_words"]?.elements ?? [] }.compactMap(\.text)
        #expect(!words.contains("replacedword"))
    }
}
