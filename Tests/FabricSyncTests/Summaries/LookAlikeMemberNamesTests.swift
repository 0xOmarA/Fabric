import FabricCore
import FabricJSON
import FabricProtocol
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Foundation
import Testing

/// Member names through the real summary projection when two members' names look alike (hostile-input A8, the lead's
/// rule of 2026-11-23): each is named alone, drawn without what is invisible or directional; two who show exactly the
/// same name have their user IDs beside it, an outside look-alike has their server beside it, and alike names on the
/// account's own server are not marked; on the incremental path as on the rebuild the audit recomputes.
@Suite(.scratchDirectory)
struct LookAlikeMemberNamesTests {
    /// Mallory's names, each looking like Alice's "Alice", with what the member list must show for him.
    static let impostors: [(trick: String, name: String, shown: String)] = [
        ("a zero-width space", "Alice\u{200B}", "Alice"),
        ("a Cyrillic capital A", "\u{0410}lice", "\u{0410}lice"),
        ("a word joiner", "Al\u{2060}ice", "Alice"),
        ("a right-to-left override", "\u{202E}Alice", "Alice"),
        ("full-width letters", "\u{FF21}\u{FF4C}\u{FF49}\u{FF43}\u{FF45}", "\u{FF21}\u{FF4C}\u{FF49}\u{FF43}\u{FF45}"),
        ("a capital I for the l", "AIice", "AIice"),
    ]

    /// Alice (the account's server) and Mallory (another server) joined under names that look alike: a name that draws
    /// exactly as Alice's gives both their user IDs beside it; any other look-alike gives Mallory her server beside her
    /// name and Alice nothing; the audit finds the stored names equal to the recomputed ones.
    @Test(arguments: impostors.indices)
    func lookAlikeNamesAreToldApartBesideTheName(_ index: Int) async throws {
        // Arrange
        let row = Self.impostors[index]
        let fixture = try await SummaryFixture.make()
        let room = RoomID.make("lookalike\(index)")
        let members = [TestMember("@alice:example.org", "join", name: "Alice"), TestMember("@mallory:evil.example", "join", name: row.name)]

        // Act
        try await fixture.join(room, state: try SummaryState.room(room, members: members))
        let names = try await Self.names(of: ["@alice:example.org", "@mallory:evil.example"], in: room, fixture: fixture)
        let audit = try await fixture.audit([room])

        // Assert
        let expected =
            row.shown == "Alice"
            ? ["Alice [@alice:example.org]", "Alice [@mallory:evil.example]"] : ["Alice", "\(row.shown) [evil.example]"]
        #expect(names == expected, "\(row.trick)")
        #expect(audit.isEmpty, "\(row.trick): \(audit)")
    }

    /// A rename into a look-alike gives the outside member her server beside her name at once, and a rename away from it
    /// takes it away again; names that only resemble each other stand alone.
    @Test func aRenameIntoALookAlikeAndAwayFromItIsFollowed() async throws {
        // Arrange
        let fixture = try await SummaryFixture.make()
        let room = RoomID.make("rename")
        let members = [TestMember("@alice:example.org", "join", name: "Alice"), TestMember("@mallory:evil.example", "join", name: "Alicia")]
        try await fixture.join(room, state: try SummaryState.room(room, members: members))
        let users = ["@alice:example.org", "@mallory:evil.example"]
        let before = try await Self.names(of: users, in: room, fixture: fixture)

        // Act
        try await fixture.state(room, [try SummaryState.member(TestMember("@mallory:evil.example", "join", name: "\u{0410}lice"), in: room)])
        let posing = try await Self.names(of: users, in: room, fixture: fixture)
        try await fixture.state(room, [try SummaryState.member(TestMember("@mallory:evil.example", "join", name: "Mallory"), in: room)])
        let after = try await Self.names(of: users, in: room, fixture: fixture)
        let audit = try await fixture.audit([room])

        // Assert
        #expect(before == ["Alice", "Alicia"])
        #expect(posing == ["Alice", "\u{0410}lice [evil.example]"])
        #expect(after == ["Alice", "Mallory"])
        #expect(audit.isEmpty, "\(audit)")
    }

    /// On the account's own server, Sam and Sam (exactly the same name) have their user IDs beside it, and Carol and a
    /// Cyrillic "Саrol" (alike, not the same) are not marked: two colleagues are two people with the same name.
    @Test func namesakesOnTheAccountsServerAreMarkedOnlyWhenExactlyTheSame() async throws {
        // Arrange
        let fixture = try await SummaryFixture.make()
        let room = RoomID.make("colleagues")
        let members = [
            TestMember("@sam:example.org", "join", name: "Sam"), TestMember("@sam.b:example.org", "join", name: "Sam"),
            TestMember("@carol:example.org", "join", name: "Carol"), TestMember("@carola:example.org", "join", name: "\u{0421}\u{0430}rol"),
        ]
        try await fixture.join(room, state: try SummaryState.room(room, members: members))

        // Act
        let names = try await Self.names(of: members.map(\.user), in: room, fixture: fixture)

        // Assert
        #expect(names == ["Sam [@sam:example.org]", "Sam [@sam.b:example.org]", "Carol", "\u{0421}\u{0430}rol"])
    }

    /// The names of `users` in `room`, in that order, each alone with what is shown beside it in brackets
    /// (`PersonAsides.inConversation` for the fixture's account); a member without one reads as "-".
    static func names(of users: [String], in room: RoomId, fixture: SummaryFixture) async throws -> [String] {
        let ids = try users.map { try UserId($0) }
        return try await fixture.read { snapshot throws(StoreFailure) in
            try ids.map { user throws(StoreFailure) in
                guard case .named(let name) = try RoomSummaryRead.memberName(of: user, in: room, snapshot: snapshot) else {
                    return "-"
                }
                let aside = try PersonAsides.inConversation(of: user, in: room, own: SummaryFixture.me, store: snapshot)
                return name.revealForDisplay() + (aside.map { " [\($0.text)]" } ?? "")
            }
        }
    }
}
