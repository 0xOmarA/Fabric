import FabricCore
import FabricJSON
import FabricProtocol
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Testing

/// Room Settings › Moderation's banned list read (`RoomFacts.bannedMembers`, DESIGN 3.18.8, R054) over a real store fed
/// through DC's state ingest: every member whose current member event is `ban`, newest ban first, with the name from
/// before the ban, the reason, the sender and the time, in pages.
@Suite(.scratchDirectory)
struct BannedMembersTests {
    /// Bob, banned by Alice for spam at the latest time with his old name only in `prev_content`, and Carol, banned by
    /// the account without a reason with her name in the ban itself, are listed newest first with their names, reasons,
    /// senders and times; Dan, joined, and Erin, who left, are not.
    @Test func bannedMembersListsEveryBannedUserWithReasonAndSender() async throws {
        // Arrange
        let harness = try await RoomStateHarness.make()
        let state = try RoomEvents.baseRoom() + [
            Self.member("@dan:example.org", #"{"membership":"join","displayname":"Dan"}"#, id: "$dan", sender: "@dan:example.org", at: 1_000),
            Self.member("@erin:example.org", #"{"membership":"leave"}"#, id: "$erin", sender: "@erin:example.org", at: 1_500),
            Self.member(
                "@carol:example.org", #"{"membership":"ban","displayname":"Carol C"}"#, id: "$carol", sender: "@me:example.org", at: 2_000),
            Self.member(
                "@bob:example.org", #"{"membership":"ban","reason":"spam"}"#, id: "$bob", sender: "@alice:example.org", at: 3_000,
                unsigned: #","unsigned":{"prev_content":{"membership":"join","displayname":"Bob B"}}"#),
        ]
        try await harness.apply(try RoomEvents.join(RoomEvents.fullSnapshot(state)))
        let facts = harness.facts

        // Act
        let page = try await harness.read { txn throws(StoreFailure) in
            try facts.bannedMembers(of: RoomEvents.room, from: .first, size: .standard, in: txn)
        }

        // Assert
        #expect(page.members.map(\.user.rawValue) == ["@bob:example.org", "@carol:example.org"])
        #expect(page.members.map(\.name) == [.known(UserText("Bob B")), .known(UserText("Carol C"))])
        #expect(page.members.map(\.reason) == [.stated("spam"), StatedReason.none])
        #expect(page.members.map(\.bannedBy.rawValue) == ["@alice:example.org", "@me:example.org"])
        #expect(page.members.map(\.bannedAt) == [ServerInstant(milliseconds: 1_700_000_003_000), ServerInstant(milliseconds: 1_700_000_002_000)])
        #expect(page.continuation == .end)
        #expect({ if case .complete = page.completeness { true } else { false } }())
    }

    /// A ban lifted later (Bob's member event `leave`, sent by Alice) leaves the list; the ban still in effect stays.
    @Test func bannedMembersExcludesUsersUnbannedSince() async throws {
        // Arrange
        let harness = try await RoomStateHarness.make()
        let state = try RoomEvents.baseRoom() + [
            Self.member("@bob:example.org", #"{"membership":"ban"}"#, id: "$bob-ban", sender: "@alice:example.org", at: 3_000),
            Self.member("@carol:example.org", #"{"membership":"ban"}"#, id: "$carol-ban", sender: "@alice:example.org", at: 2_000),
        ]
        try await harness.apply(try RoomEvents.join(RoomEvents.fullSnapshot(state)))
        let facts = harness.facts
        let before = try await harness.read { txn throws(StoreFailure) in
            try facts.bannedMembers(of: RoomEvents.room, from: .first, size: .standard, in: txn)
        }

        // Act
        try await harness.apply(
            try RoomEvents.join(
                RoomEvents.after([Self.member("@bob:example.org", #"{"membership":"leave"}"#, id: "$bob-unban", sender: "@alice:example.org", at: 4_000)])))
        let after = try await harness.read { txn throws(StoreFailure) in
            try facts.bannedMembers(of: RoomEvents.room, from: .first, size: .standard, in: txn)
        }

        // Assert
        #expect(before.members.map(\.user.rawValue) == ["@bob:example.org", "@carol:example.org"])
        #expect(after.members.map(\.user.rawValue) == ["@carol:example.org"])
    }

    /// Five bans read two at a time come newest first across three pages, two bans of the same instant ordered by user
    /// ID, each page continuing exactly after the last one shown, and the last page ending the list.
    @Test func bannedMembersPageNewestFirstFromTheLastOneShown() async throws {
        // Arrange
        let harness = try await RoomStateHarness.make()
        let bans = try [("@u1:example.org", 1_000), ("@u2:example.org", 2_000), ("@u3b:example.org", 3_000), ("@u3a:example.org", 3_000), ("@u5:example.org", 5_000)]
            .map { user, at in try Self.member(user, #"{"membership":"ban"}"#, id: "$ban-\(user.dropFirst().prefix(3))", sender: "@alice:example.org", at: at) }
        try await harness.apply(try RoomEvents.join(RoomEvents.fullSnapshot(try RoomEvents.baseRoom() + bans)))
        let facts = harness.facts
        let size = BannedPageSize(clamping: 2)

        // Act
        let first = try await harness.read { txn throws(StoreFailure) in try facts.bannedMembers(of: RoomEvents.room, from: .first, size: size, in: txn) }
        guard case .more(let second) = first.continuation else {
            Issue.record("the first page ended the list")
            return
        }
        let middle = try await harness.read { txn throws(StoreFailure) in
            try facts.bannedMembers(of: RoomEvents.room, from: .after(second), size: size, in: txn)
        }
        guard case .more(let third) = middle.continuation else {
            Issue.record("the second page ended the list")
            return
        }
        let last = try await harness.read { txn throws(StoreFailure) in
            try facts.bannedMembers(of: RoomEvents.room, from: .after(third), size: size, in: txn)
        }

        // Assert
        #expect(first.members.map(\.user.rawValue) == ["@u5:example.org", "@u3a:example.org"])
        #expect(middle.members.map(\.user.rawValue) == ["@u3b:example.org", "@u2:example.org"])
        #expect(last.members.map(\.user.rawValue) == ["@u1:example.org"])
        #expect(last.continuation == .end)
    }

    /// A member event of `user` with `content`, sent by `sender` `offset` milliseconds after 1700000000000.
    private static func member(_ user: String, _ content: String, id: String, sender: String, at offset: Int64, unsigned: String = "") throws
        -> Decoded<TimelineEvent>
    {
        try RoomEvents.decode(
            """
            {"event_id":"\(id)","type":"m.room.member","state_key":"\(user)","sender":"\(sender)",\
            "origin_server_ts":\(1_700_000_000_000 + offset),"content":\(content)\(unsigned)}
            """)
    }
}
