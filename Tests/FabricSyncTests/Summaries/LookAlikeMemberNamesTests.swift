import FabricCore
import FabricJSON
import FabricProtocol
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Foundation
import Testing

/// Member names through the real summary projection when two members' names look alike (hostile-input A8): each is
/// shown with their user ID, their names drawn without what is invisible or directional, on the incremental path as on
/// the rebuild the audit recomputes.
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

    /// Alice and Mallory joined under names that look alike: both names carry their user IDs, Mallory's drawn without
    /// its invisible characters, and the audit finds the stored names equal to the recomputed ones.
    @Test(arguments: impostors.indices)
    func lookAlikeNamesBothShowTheirUserIDs(_ index: Int) async throws {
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
        #expect(names == ["Alice (@alice:example.org)", "\(row.shown) (@mallory:evil.example)"], "\(row.trick)")
        #expect(audit.isEmpty, "\(row.trick): \(audit)")
    }

    /// A rename into a look-alike disambiguates both members at once, and a rename away from it gives both their names
    /// alone again; names that only resemble each other stand alone.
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
        #expect(posing == ["Alice (@alice:example.org)", "\u{0410}lice (@mallory:evil.example)"])
        #expect(after == ["Alice", "Mallory"])
        #expect(audit.isEmpty, "\(audit)")
    }

    /// The stored names of `users` in `room`, in that order; a member without one reads as "-".
    static func names(of users: [String], in room: RoomId, fixture: SummaryFixture) async throws -> [String] {
        let ids = try users.map { try UserId($0) }
        return try await fixture.read { snapshot throws(StoreFailure) in
            try ids.map { user throws(StoreFailure) in
                switch try RoomSummaryRead.memberName(of: user, in: room, snapshot: snapshot) {
                case .named(let name): name.revealForDisplay()
                case .notNamed: "-"
                }
            }
        }
    }
}
