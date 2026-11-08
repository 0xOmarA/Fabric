import FabricAgentAccessFixtures
import FabricCore
import FabricStore
import FabricSync
import Testing

/// `fixture_moderate`'s already-done decision over the member list as alice's store holds it (agent access 7.4): a
/// person's member record decides, absence decides only when the list is complete, and the membership the outcome
/// reports is the one that holds. No rig: the decision is a pure function of a `MemberSet`, so each case runs in
/// microseconds and covers what a scenario room can show only with a lazy-loaded window.
@Suite struct FixtureModerationStandingTests {
    /// Bob, whom every case names.
    private static func bob() throws -> UserId {
        try UserId("@bob:fixture.test")
    }

    /// A list that holds `members`, complete as of commit 1.
    private static func complete(_ members: [MemberRecord]) throws -> MemberSet {
        MemberSet(members: members, completeness: .complete(asOf: try CommitSeq(1)))
    }

    /// Under lazy-loaded members (partial coverage) a kick of a person with no record is not already done: the step and
    /// the command go ahead, since the person may still be joined.
    @Test func kickOfAnUnlistedPersonUnderPartialMembersGoesAhead() throws {
        // Arrange
        let members = MemberSet(members: [], completeness: .partial(.partialData))

        // Act
        let standing = FixtureModeration.kick.standing(of: try Self.bob(), in: members)

        // Assert
        #expect(standing == .needsChange)
    }

    /// Under partial coverage an unban of a person with no record goes ahead too: the person may still be banned.
    @Test func unbanOfAnUnlistedPersonUnderPartialMembersGoesAhead() throws {
        // Arrange
        let members = MemberSet(members: [], completeness: .partial(.notYetLoaded))

        // Act
        let standing = FixtureModeration.unban.standing(of: try Self.bob(), in: members)

        // Assert
        #expect(standing == .needsChange)
    }

    /// With the complete list, a kick of a person with no record is already done, and the outcome says `leave`.
    @Test func kickOfAnUnlistedPersonUnderCompleteMembersIsDoneAsLeave() throws {
        // Arrange
        let members = try Self.complete([])

        // Act
        let standing = FixtureModeration.kick.standing(of: try Self.bob(), in: members)

        // Assert
        #expect(standing == .holds(.leave))
    }

    /// Under partial coverage a person's own record still decides: a banned bob's kick is done, reported as `ban`.
    @Test func kickOfABannedPersonIsDoneAsBanEvenUnderPartialMembers() throws {
        // Arrange
        let members = MemberSet(members: [MemberRecord(user: try Self.bob(), membership: .ban)], completeness: .partial(.partialData))

        // Act
        let standing = FixtureModeration.kick.standing(of: try Self.bob(), in: members)

        // Assert
        #expect(standing == .holds(.ban))
    }

    /// An unban of a joined person is done, and the outcome reports `join`, the membership that holds, not `leave`.
    @Test func unbanOfAJoinedPersonIsDoneAsJoin() throws {
        // Arrange
        let members = try Self.complete([MemberRecord(user: try Self.bob(), membership: .join)])

        // Act
        let standing = FixtureModeration.unban.standing(of: try Self.bob(), in: members)

        // Assert
        #expect(standing == .holds(.join))
    }

    /// An invite of a joined person is done, and the outcome reports `join`, not `invite`.
    @Test func inviteOfAJoinedPersonIsDoneAsJoin() throws {
        // Arrange
        let members = try Self.complete([MemberRecord(user: try Self.bob(), membership: .join)])

        // Act
        let standing = FixtureModeration.invite.standing(of: try Self.bob(), in: members)

        // Assert
        #expect(standing == .holds(.join))
    }

    /// A ban of a joined person goes ahead, and so does a kick: neither state holds.
    @Test func banAndKickOfAJoinedPersonGoAhead() throws {
        // Arrange
        let members = try Self.complete([MemberRecord(user: try Self.bob(), membership: .join)])

        // Act
        let ban = FixtureModeration.ban.standing(of: try Self.bob(), in: members)
        let kick = FixtureModeration.kick.standing(of: try Self.bob(), in: members)

        // Assert
        #expect([ban, kick] == [.needsChange, .needsChange])
    }

    /// A record whose membership the spec does not define decides nothing: the change goes ahead.
    @Test func unknownMembershipGoesAhead() throws {
        // Arrange
        let members = try Self.complete([MemberRecord(user: try Self.bob(), membership: .unknown)])

        // Act
        let standing = FixtureModeration.unban.standing(of: try Self.bob(), in: members)

        // Assert
        #expect(standing == .needsChange)
    }
}
