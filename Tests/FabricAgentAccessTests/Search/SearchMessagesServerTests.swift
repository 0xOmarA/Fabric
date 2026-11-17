import FabricCore
import FabricJSON
import FabricMCP
import FabricSearch
import Testing

@testable import FabricAgentAccess

/// When `search_messages` sends the query to the user's server (search spec C2, C3; agent access 15.17; the lead's
/// rule 2): only under `server: auto`, only for unencrypted conversations in scope whose older history is not on this
/// Mac, never for an encrypted one, never for a guest, once per search; every case is stated in `coverage.server`.
struct SearchMessagesServerTests {
    /// The world: an unencrypted and an encrypted conversation whose history here is partial, and a complete one.
    private static func world(guest: Bool = false, answer: ServerSearchAnswer = .searched) throws -> StandInSearch {
        let plainGap = try SearchWorld.room("plaingap")
        let secretGap = try SearchWorld.room("secretgap")
        let full = try SearchWorld.room("full")
        return StandInSearch(
            me: AccessWorld.alice, people: try SearchWorld.people(),
            rooms: [
                StandInRoom(plainGap, "Old Plain", history: .partial), StandInRoom(secretGap, "Old Secret", encrypted: true, history: .notDownloaded),
                StandInRoom(full, "Full"),
            ],
            messages: [
                try SearchWorld.message("g1", in: plainGap, "budget one", second: 1),
                try SearchWorld.message("s1", in: secretGap, "budget two", second: 2),
                try SearchWorld.message("f1", in: full, "budget three", second: 3),
            ],
            guest: guest, serverAnswer: answer)
    }

    /// The `coverage.server` of a result.
    private static func server(_ outcome: CallOutcome) -> String? {
        outcome.structured?[member: "summary"]?[member: "coverage"]?[member: "server"]?.text
    }

    /// Under `server: auto` the server is asked once, about the unencrypted conversation with a gap only. Mistake it
    /// catches: the encrypted conversation's gap sent too (its query would leave this Mac about an encrypted room).
    @Test func autoAsksAboutTheUnencryptedGapOnly() async throws {
        // Arrange
        let standIn = try Self.world()
        let server = try SearchWorld.server(standIn)

        // Act
        let outcome = try await SearchWorld.search(server, #"{"query":"budget"}"#)

        // Assert
        #expect(standIn.log.serverAsks == [[try SearchWorld.room("plaingap")]])
        #expect(Self.server(outcome) == "searched")
    }

    /// `server: never` sends nothing and says `not_asked`. Mistake it catches: `server` ignored.
    @Test func neverSendsNothing() async throws {
        // Arrange
        let standIn = try Self.world()
        let server = try SearchWorld.server(standIn)

        // Act
        let outcome = try await SearchWorld.search(server, #"{"query":"budget","server":"never"}"#)

        // Assert
        #expect(standIn.log.serverAsks.isEmpty)
        #expect(Self.server(outcome) == "not_asked")
    }

    /// A guest's search never reaches the server and says `not_available_to_guest`. Mistake it catches: the account's
    /// `serverSearch` fact not checked.
    @Test func guestSendsNothing() async throws {
        // Arrange
        let standIn = try Self.world(guest: true)
        let server = try SearchWorld.server(standIn)

        // Act
        let outcome = try await SearchWorld.search(server, #"{"query":"budget"}"#)

        // Assert
        #expect(standIn.log.serverAsks.isEmpty)
        #expect(Self.server(outcome) == "not_available_to_guest")
    }

    /// A scope whose only gap is encrypted, and one with no gap, send nothing and say `not_needed`. Mistake it
    /// catches: the server asked whenever any conversation of the account has a gap, or about an encrypted one.
    @Test func noUnencryptedGapInScopeSendsNothing() async throws {
        // Arrange
        let standIn = try Self.world()
        let server = try SearchWorld.server(standIn)

        // Act
        let encrypted = try await SearchWorld.search(server, #"{"query":"budget","conversations":["!secretgap:example.org"]}"#)
        let complete = try await SearchWorld.search(server, #"{"query":"budget in:!full:example.org"}"#)

        // Assert
        #expect(standIn.log.serverAsks.isEmpty)
        #expect(Self.server(encrypted) == "not_needed")
        #expect(Self.server(complete) == "not_needed")
    }

    /// What the server answered is stated: failed, offline, unsupported. Mistake it catches: every answer reported as
    /// searched.
    @Test(arguments: [(ServerSearchAnswer.failed, "failed"), (.offline, "offline"), (.unsupported, "unsupported")])
    func theServersAnswerIsStated(_ answer: ServerSearchAnswer, _ stated: String) async throws {
        // Arrange
        let server = try SearchWorld.server(try Self.world(answer: answer))

        // Act
        let outcome = try await SearchWorld.search(server, #"{"query":"budget"}"#)

        // Assert
        #expect(Self.server(outcome) == stated)
    }

    /// Later pages never ask again and report the first page's answer. Mistake it catches: the server asked on every
    /// page (the query sent again for each page of one search).
    @Test func laterPagesDoNotAskAgain() async throws {
        // Arrange
        let standIn = try Self.world()
        let server = try SearchWorld.server(standIn)
        let first = try await SearchWorld.search(server, #"{"query":"budget","limit":1}"#)
        let cursor = try #require(first.structured?[member: "next_cursor"]?.text)

        // Act
        let second = try await SearchWorld.search(server, #"{"query":"budget","limit":1,"cursor":"\#(cursor)"}"#)

        // Assert
        #expect(standIn.log.serverAsks.count == 1)
        #expect(Self.server(second) == "searched")
    }
}
