import FabricCore
import FabricJSON
import FabricMCP
import FabricRuntime
import FabricSearch
import FabricStore
import Foundation
import Testing

@testable import FabricAgentAccess

/// What `search_messages` costs and what it never does (agent access 5.4, 12.1, 15.17; the lead's rules 3 and 7 and
/// decision 7): it reads only the messages it returns, sized against the result budget before they are read; it is
/// charged `read`, plus `homeserverRead` only when the server is asked; and it submits nothing, so nothing another
/// person can see comes of a search.
struct SearchMessagesCostTests {
    /// `count` messages in one room holding "budget", each `length` repetitions of `filler` long.
    private static func world(count: Int, filler: String = "", length: Int = 0) throws -> StandInSearch {
        let room = try SearchWorld.room("plain")
        let padding = String(repeating: filler, count: length)
        return StandInSearch(
            me: AccessWorld.alice, people: try SearchWorld.people(), rooms: [StandInRoom(room, "Planning", history: .partial)],
            messages: try (0..<count).map { index in
                try SearchWorld.message("m\(index)", in: room, "\(padding) budget item \(index) \(padding)", second: Int64(index))
            })
    }

    /// The event IDs of a result's results.
    private static func events(_ outcome: CallOutcome) -> [String] {
        (outcome.structured?[member: "results"]?.elements ?? []).compactMap { $0[member: "message"]?[member: "id"]?.text }
    }

    /// A page of 20 with no context reads exactly the 20 messages it returns and no context. Mistake it catches: the
    /// messages of every hit the reader returned read whatever the page keeps.
    @Test func pageOfTwentyReadsOnlyWhatItReturns() async throws {
        // Arrange
        let standIn = try Self.world(count: 30)
        let server = try SearchWorld.server(standIn)

        // Act
        let outcome = try await SearchWorld.search(server, #"{"query":"budget","server":"never"}"#)

        // Assert
        #expect(Self.events(outcome).count == 20)
        #expect(standIn.log.messagesRead.map(\.rawValue).sorted() == Self.events(outcome).sorted())
        #expect(standIn.log.contexts.isEmpty)
    }

    /// A page the budget stops early reads the messages and the context of the results it returns and of no other, so
    /// the framework's trim never drops a result already read. Mistake it catches: results sized after their messages
    /// are read (or not at all, leaving the trim to drop read results).
    @Test func budgetStopsTheReadsBeforeTheyHappen() async throws {
        // Arrange
        let standIn = try Self.world(count: 60, filler: "lorem ipsum dolor ", length: 130)
        let server = try SearchWorld.server(standIn)

        // Act
        let outcome = try await SearchWorld.search(server, #"{"query":"budget","limit":50,"context":5,"server":"never"}"#)

        // Assert
        let returned = Self.events(outcome)
        #expect(!returned.isEmpty && returned.count < 50)
        #expect(standIn.log.messagesRead.map(\.rawValue).sorted() == returned.sorted())
        #expect(standIn.log.contexts.map(\.rawValue).sorted() == returned.sorted())
        #expect(outcome.resultText.count <= 48_000)
    }

    /// The tool's rate is `read`; asking the server charges `homeserverRead` once, and a search that does not ask it
    /// charges none. Mistake it catches: the server asked without the extra charge.
    @Test func serverAskIsChargedHomeserverReadAndNothingElseIs() async throws {
        // Arrange
        let standIn = try Self.world(count: 3)
        let (server, world) = try SearchWorld.serverAndWorld(standIn)
        world.quotas.limit(.homeserverRead, to: 100)
        let descriptor = try SearchWorld.catalog().descriptors.first

        // Act
        _ = try await SearchWorld.search(server, #"{"query":"budget","server":"never"}"#)
        let beforeAsk = world.quotas.used(.homeserverRead, client: AccessWorld.client, account: AccessWorld.aliceKey)
        _ = try await SearchWorld.search(server, #"{"query":"budget"}"#)
        let afterAsk = world.quotas.used(.homeserverRead, client: AccessWorld.client, account: AccessWorld.aliceKey)

        // Assert
        #expect(descriptor?.rate == .read)
        #expect(standIn.log.serverAsks.count == 1)
        #expect(beforeAsk == 0)
        #expect(afterAsk == 1)
    }

    /// Nothing another person can see (rule 3): the tool reads Read Only with no argument that raises it, declares no
    /// effect others see, and a search with context and the server submits no command at all (no read mark, no
    /// receipt, no join, no key request). Mistake it catches: a scope raise or a visible effect declared on the tool.
    @Test func searchSubmitsNothingAndDeclaresNothingOthersSee() async throws {
        // Arrange
        let standIn = try Self.world(count: 5)
        let (server, world) = try SearchWorld.serverAndWorld(standIn)
        let descriptor = try #require(try SearchWorld.catalog().descriptors.first)

        // Act
        _ = try await SearchWorld.search(server, #"{"query":"budget","context":2}"#)

        // Assert
        #expect(descriptor.baseScope == .read)
        #expect(descriptor.raises.isEmpty)
        #expect(descriptor.othersSee.isEmpty)
        #expect(descriptor.asksAbout.isEmpty)
        #expect(!world.trace.all.contains { $0.hasPrefix("submit") })
    }
}

/// Other people's text in `search_messages`' answer (agent access 4.9; the lead's rule 4): every string that came from
/// a message, a name or the query is untrusted text in the schema, and an excerpt is cut on characters a person sees
/// as one, never on bytes or inside a character.
struct SearchMessagesTextTests {
    /// The output schema's string leaves, each with its path, `description` and `format`.
    private static func strings(_ schema: JSONValue, at path: String = "") -> [(path: String, description: String?, format: String?, isEnum: Bool)] {
        var found: [(String, String?, String?, Bool)] = []
        if schema[member: "type"]?.text == "string" {
            found.append((path, schema[member: "description"]?.text, schema[member: "format"]?.text, schema[member: "enum"] != nil))
        }
        if case .object(let properties)? = schema[member: "properties"] {
            for key in properties.keys {
                if let child = properties[key] {
                    found += strings(child, at: path + "/" + key.rawValue)
                }
            }
        }
        if let items = schema[member: "items"] {
            found += strings(items, at: path + "/*")
        }
        for alternative in schema[member: "anyOf"]?.elements ?? [] {
            found += strings(alternative, at: path)
        }
        return found
    }

    /// Every free-text string of the output (texts, names, matched words, the echo of the query) carries 4.9's fixed
    /// sentence in its description (after the field's own words); only identifiers, links, instants, cursors, media
    /// handles and enumerations are without it. Mistake it catches: a
    /// result's or the echo's text written as an ordinary string.
    @Test func everyFreeTextIsUntrustedInTheSchema() throws {
        // Arrange
        let descriptor = try #require(try SearchWorld.catalog().descriptors.first)

        // Act
        let leaves = Self.strings(descriptor.outputSchema)

        // Assert
        let plain = leaves.filter { leaf in
            leaf.description?.contains(UntrustedText.fixedDescription) != true && !leaf.isEnum && leaf.format == nil
                && !leaf.path.hasSuffix("/next_cursor") && leaf.description?.contains("fabric://media/") != true
        }
        #expect(plain.map(\.path) == [])
        #expect(leaves.contains { $0.path == "/results/*/matched_words/*" && $0.description?.contains(UntrustedText.fixedDescription) == true })
        #expect(leaves.contains { $0.path == "/summary/understood/terms/*" && $0.description?.contains(UntrustedText.fixedDescription) == true })
    }

    /// 400 accented or CJK characters, 800 to 1,200 bytes, are under the limit of 600 and are not cut. Mistake it
    /// catches: the limit counted in bytes (or UTF-16 units).
    @Test func limitCountsCharactersNotBytes() {
        // Arrange
        let texts = [String(repeating: "é", count: 400), String(repeating: "日本", count: 200), String(repeating: "👍🏽", count: 400)]

        // Act
        let excerpts = texts.map { UntrustedText.excerpt(UserText($0), around: nil, limit: 600) }

        // Assert
        #expect(excerpts.map(\.cut) == [false, false, false])
        #expect(excerpts.map { $0.text.userText.revealForDisplay() } == texts)
    }

    /// Flags, skin-toned emoji and letters with combining accents over the limit are cut between characters: the
    /// excerpt is at most 600 characters, each the same character as in the text, with the cut marked. Mistake it
    /// catches: a cut inside a character (by Unicode scalar), leaving half a flag or a lone accent.
    @Test func cutNeverFallsInsideACharacter() {
        // Arrange
        let texts = [
            String(repeating: "🇸🇪", count: 700), String(repeating: "e\u{301}", count: 700), String(repeating: "👩🏽‍💻", count: 650) + " budget",
        ]

        // Act
        let excerpts = texts.map { UntrustedText.excerpt(UserText($0), around: UserText("budget"), limit: 600) }

        // Assert
        for (text, excerpt) in zip(texts, excerpts) {
            let shown = excerpt.text.userText.revealForDisplay()
            #expect(excerpt.cut)
            #expect(shown.count <= 600)
            let wholes = Set(text)
            #expect(shown.allSatisfy { $0 == "\u{2026}" || wholes.contains($0) || $0 == " " || "budget".contains($0) })
            #expect(text.contains(shown.replacingOccurrences(of: "\u{2026}", with: "")))
        }
    }

    /// A message of 700 flags comes back through the tool as an excerpt of at most 600 whole flags, marked cut. The
    /// eight characters before the flags make a cut counted in scalars land inside a flag. Mistake it catches: the
    /// tool's own cut done on another unit than the character.
    @Test func resultExcerptIsCutOnCharacters() async throws {
        // Arrange
        let room = try SearchWorld.room("plain")
        let standIn = StandInSearch(
            me: AccessWorld.alice, people: try SearchWorld.people(), rooms: [StandInRoom(room, "Planning")],
            messages: [try SearchWorld.message("flags", in: room, "budget  " + String(repeating: "🇸🇪", count: 700), second: 1)])
        let server = try SearchWorld.server(standIn)

        // Act
        let outcome = try await SearchWorld.search(server, #"{"query":"budget"}"#)

        // Assert
        let message = outcome.structured?[member: "results"]?.elements.first?[member: "message"]
        let text = try #require(message?[member: "text"]?.text)
        #expect(text.count <= 600)
        #expect(text.allSatisfy { $0 == "🇸🇪" || $0 == "\u{2026}" || "budget ".contains($0) })
        #expect(message?[member: "text_truncated"] == .bool(true))
    }

    /// A person whose only conversation the grant hides, whom a wrong resolver names anyway (decision 6): the tool
    /// cannot know where a person is a member, so it cannot refuse the person, but nothing of the hidden conversation
    /// comes back, no result, no room ID, no text. The person-level rule is the resolver's (Search B,
    /// `people-follow-the-grant`). Mistake it catches: results kept without the grant's check of their conversation.
    @Test func hiddenOnlyPersonShowsNothingOfTheHiddenConversation() async throws {
        // Arrange
        let plain = try SearchWorld.room("plain")
        let secret = try SearchWorld.room("secret")
        let dana = try UserId("@dana:example.org")
        let standIn = StandInSearch(
            me: AccessWorld.alice, people: try SearchWorld.people() + [ResolvedPerson(userID: dana, displayName: "Dana")],
            rooms: [StandInRoom(plain, "Planning"), StandInRoom(secret, "Secret Planning", encrypted: true)],
            messages: [
                try SearchWorld.message("d1", in: secret, "budget from dana classified", second: 1, sender: dana),
                try SearchWorld.message("p1", in: plain, "budget from bob", second: 2),
            ],
            leaky: true)
        let server = try SearchWorld.server(standIn, rooms: .unencryptedOnly)

        // Act
        let outcome = try await SearchWorld.search(server, #"{"query":"budget from:Dana"}"#)

        // Assert
        #expect(Self.events(outcome).isEmpty)
        #expect(!outcome.resultText.contains("!secret:example.org"))
        #expect(!outcome.resultText.contains("classified"))
    }

    /// The event IDs of a result's results.
    private static func events(_ outcome: CallOutcome) -> [String] {
        (outcome.structured?[member: "results"]?.elements ?? []).compactMap { $0[member: "message"]?[member: "id"]?.text }
    }
}
