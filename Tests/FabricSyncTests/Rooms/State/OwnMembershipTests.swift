import FabricCore
import FabricJSON
import FabricProtocol
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Testing

/// The own-membership machine, its epochs, seals and coverage resets (DC 6.7, 9.1, 9.2; D24).
@Suite(.scratchDirectory)
struct OwnMembershipTests {
    /// A join whose state block carries `m.room.create` is a complete snapshot: full state, a complete member
    /// list and no refresh, so a large join is downloaded once (D24, attack R2-PERFORMANCE-01).
    @Test func joinWithCreateInStateBlockIsCompleteWithoutRefresh() async throws {
        // Arrange
        let harness = try await RoomStateHarness.make()
        let join = try RoomEvents.join(RoomEvents.after(try RoomEvents.baseRoom()))

        // Act
        let outcome = try await harness.apply(join)
        let presence = try await harness.meta(RoomEvents.room)
        let commit = try await harness.commit()

        // Assert
        #expect(outcome.membership == .transition(OwnMembershipTransition(from: .unseen, to: .joined)))
        #expect(outcome.refresh == .notNeeded)
        #expect(
            presence
                == .known(
                    RoomMeta(
                        ownMembership: .joined, membershipEpoch: try MembershipEpoch(1), roomEpoch: try RoomEpoch(1), live: .sealed,
                        stateCoverage: .full(asOf: commit), memberCoverage: .complete(asOf: commit))))
    }

    /// A server without `state_after` (DC 6.10) answers a new room's join with legacy `state` that is empty and a
    /// timeline that starts at the room's create event: the block plus the replayed timeline is the whole state, so
    /// the join is complete without a refresh, as a block carrying the create event is (D24; found by W13.1's
    /// `spec-minimum` sweep, where such a join stayed stale with a partial member list).
    @Test func legacyJoinWhoseTimelineStartsAtCreateIsCompleteWithoutRefresh() async throws {
        // Arrange
        let harness = try await RoomStateHarness.make()
        let join = try RoomEvents.join(RoomEvents.legacy([]), timeline: try RoomEvents.baseRoom())

        // Act
        let outcome = try await harness.apply(join)
        let presence = try await harness.meta(RoomEvents.room)
        let commit = try await harness.commit()

        // Assert
        #expect(outcome.membership == .transition(OwnMembershipTransition(from: .unseen, to: .joined)))
        #expect(outcome.refresh == .notNeeded)
        #expect(
            presence
                == .known(
                    RoomMeta(
                        ownMembership: .joined, membershipEpoch: try MembershipEpoch(1), roomEpoch: try RoomEpoch(1), live: .sealed,
                        stateCoverage: .full(asOf: commit), memberCoverage: .complete(asOf: commit))))
    }

    /// A server that lazy-loads members it was not asked to (DC 6.10, the `lazy-everywhere` profile) drops the member
    /// event of a user who joined during a gap; the batch's summary still counts them. A complete member list whose
    /// joined members fall short of `m.joined_member_count` becomes partial, so an encrypted send fetches the members
    /// first (C17); the same counts with every member present leave it complete.
    @Test func memberCountAboveTheIndexMarksTheListPartial() async throws {
        // Arrange
        let harness = try await RoomStateHarness.make()
        try await harness.apply(try RoomEvents.join(RoomEvents.after(try RoomEvents.baseRoom())))
        let afterJoin = Completeness.complete(asOf: try await harness.commit())
        let matching = try Self.counted(joined: 2)
        let short = try Self.counted(joined: 3)

        // Act
        try await harness.apply(matching)
        let afterMatching = try await harness.meta(RoomEvents.room)
        try await harness.apply(short)
        let afterShort = try await harness.meta(RoomEvents.room)

        // Assert
        guard case .known(let kept) = afterMatching, case .known(let lowered) = afterShort else {
            Issue.record("the room has no metadata: \(afterMatching), \(afterShort)")
            return
        }
        #expect(kept.memberCoverage == afterJoin)
        #expect(lowered.memberCoverage == .partial(.partialData))
    }

    /// An incremental join-section delta with no state and a summary of `joined` joined members.
    private static func counted(joined: Int64) throws -> RoomDelta {
        RoomDelta(
            room: RoomEvents.room, section: .join, state: RoomEvents.after([]),
            timeline: TimelineBatch(events: [], limited: .notLimited, prevBatch: nil, requestedLimit: try TimelineLimit(20)), receipts: [],
            accountData: [],
            hints: ServerRoomHints(
                summary: RoomSummaryHints(heroes: .absent, joinedMemberCount: .present(joined), invitedMemberCount: .present(0)),
                unread: .none, threadUnread: .absent))
    }

    /// A rejoin whose block has no create event seals the live end, makes the state stale since the new epoch,
    /// marks the member list not loaded, moves both epochs and asks for `sync.refreshRoomState` (DC 9.1).
    @Test func rejoinWithoutCreateSealsStaleAndAsksForRefresh() async throws {
        // Arrange
        let harness = try await RoomStateHarness.make()
        try await harness.apply(try RoomEvents.join(RoomEvents.fullSnapshot(try RoomEvents.baseRoom())))
        try await harness.apply(
            try RoomEvents.delta(
                .leave, RoomEvents.after([try RoomEvents.state("m.room.member", "@me:example.org", #"{"membership":"leave"}"#, id: "$left")])))
        let rejoin = try RoomEvents.join(
            RoomEvents.after([try RoomEvents.state("m.room.member", "@me:example.org", #"{"membership":"join"}"#, id: "$rejoined")]))

        // Act
        let outcome = try await harness.apply(rejoin)
        let presence = try await harness.meta(RoomEvents.room)
        let commit = try await harness.commit()

        // Assert
        #expect(outcome.membership == .transition(OwnMembershipTransition(from: .stored(.left), to: .joined)))
        #expect(outcome.refresh == .needed)
        #expect(
            presence
                == .known(
                    RoomMeta(
                        ownMembership: .joined, membershipEpoch: try MembershipEpoch(2), roomEpoch: try RoomEpoch(2), live: .sealed,
                        stateCoverage: .stale(.epochChanged, since: commit), memberCoverage: .partial(.notYetLoaded))))
    }

    /// Leaving with the own leave event takes effect at once, seals the live end and moves no epoch (DC 9.1).
    @Test func ownLeaveEventLeavesAtOnceWithoutMovingEpochs() async throws {
        // Arrange
        let harness = try await RoomStateHarness.make()
        try await harness.apply(try RoomEvents.join(RoomEvents.fullSnapshot(try RoomEvents.baseRoom())))
        let leave = try RoomEvents.delta(
            .leave, RoomEvents.after([try RoomEvents.state("m.room.member", "@me:example.org", #"{"membership":"ban"}"#, id: "$banned")]))

        // Act
        let outcome = try await harness.apply(leave)
        let presence = try await harness.meta(RoomEvents.room)

        // Assert
        #expect(outcome.membership == .transition(OwnMembershipTransition(from: .stored(.joined), to: .banned)))
        guard case .known(let meta) = presence else {
            Issue.record("expected the room's metadata, got \(presence)")
            return
        }
        #expect(meta.ownMembership == .banned)
        #expect(meta.membershipEpoch == (try MembershipEpoch(1)))
        #expect(meta.live == .sealed)
    }

    /// A `join` section for a room the user left, without an own member event, is a mismatch and changes
    /// nothing (DC 9.1, C49).
    @Test func joinSectionWithoutOwnEventAfterLeaveIsVerifiedFirst() async throws {
        // Arrange
        let harness = try await RoomStateHarness.make()
        try await harness.apply(try RoomEvents.join(RoomEvents.fullSnapshot(try RoomEvents.baseRoom())))
        try await harness.applyOwnMembership(.left, room: RoomEvents.room)
        let before = try await harness.meta(RoomEvents.room)

        // Act
        let outcome = try await harness.apply(try RoomEvents.join(RoomEvents.after([])))
        let after = try await harness.meta(RoomEvents.room)

        // Assert
        #expect(outcome.membership == .mismatch(OwnMembershipMismatch(stored: .left, section: .join)))
        #expect(outcome.refresh == .notNeeded)
        #expect(after == before)
    }

    /// An invite section records the stripped state with its inviter; joining afterwards drops it (DC 9.2).
    @Test func inviteSectionRecordsInviterAndJoinEndsTheInvite() async throws {
        // Arrange
        let harness = try await RoomStateHarness.make()
        let stripped = StrippedRoomState(events: [
            Decoded<StrippedStateEvent>.decode(
                from: try JSONDocument.parse(
                    Array(#"{"type":"m.room.name","state_key":"","sender":"@bob:example.org","content":{"name":"Party"}}"#.utf8)
                ).root),
            Decoded<StrippedStateEvent>.decode(
                from: try JSONDocument.parse(
                    Array(#"{"type":"m.room.member","state_key":"@me:example.org","sender":"@bob:example.org","content":{"membership":"invite"}}"#.utf8)
                ).root),
        ])
        let facts = harness.facts
        let room = RoomEvents.room

        // Act
        let invited = try await harness.apply(try RoomEvents.delta(.invite(stripped), RoomEvents.after([])))
        let whileInvited = try await harness.read { txn throws(StoreFailure) in try facts.ownMembership(of: room, in: txn) }
        try await harness.apply(try RoomEvents.join(RoomEvents.after(try RoomEvents.baseRoom())))
        let afterJoin = try await harness.read { txn throws(StoreFailure) in try facts.ownMembership(of: room, in: txn) }

        // Assert
        #expect(invited.membership == .transition(OwnMembershipTransition(from: .unseen, to: .invited)))
        #expect(whileInvited == .known(.invited(inviter: .named(try UserId("@bob:example.org")))))
        #expect(afterJoin == .known(.joined))
    }

    /// A snapshot fetched outside the stream (a bootstrap chunk) never changes the own membership, even when it
    /// carries an own member event that disagrees (DC 6.5).
    @Test func fetchedSnapshotNeverChangesOwnMembership() async throws {
        // Arrange
        let harness = try await RoomStateHarness.make()
        try await harness.apply(try RoomEvents.join(RoomEvents.fullSnapshot(try RoomEvents.baseRoom())))
        let issued = try await harness.commit()
        let chunk = try RoomEvents.join(
            RoomEvents.fullSnapshot(
                try RoomEvents.baseRoom().filter { $0.eventIdText != "$me" }
                    + [try RoomEvents.state("m.room.member", "@me:example.org", #"{"membership":"leave"}"#, id: "$oldLeave")]))

        // Act
        let outcome = try await harness.apply(chunk, from: .fetchedSnapshot(issuedAt: issued))
        let presence = try await harness.meta(RoomEvents.room)

        // Assert
        #expect(outcome.membership == .unchanged(.joined))
        guard case .known(let meta) = presence else {
            Issue.record("expected the room's metadata, got \(presence)")
            return
        }
        #expect(meta.ownMembership == .joined)
    }

    /// The pure machine: every evidence against every stored value, as the table of DC 9.1 states it.
    @Test func machineFollowsTheOwnMembershipTable() {
        // Arrange
        let cases: [(PriorMembership, OwnMembershipEvidence, OwnMembershipDecision)] = [
            (.unseen, .sectionOnly(.join), .transition(OwnMembershipTransition(from: .unseen, to: .joined))),
            (.unseen, .sectionOnly(.leave), .transition(OwnMembershipTransition(from: .unseen, to: .left))),
            (.stored(.joined), .sectionOnly(.join), .unchanged(.joined)),
            (.stored(.joined), .sectionOnly(.leave), .mismatch(OwnMembershipMismatch(stored: .joined, section: .leave))),
            (.stored(.invited), .sectionOnly(.leave), .mismatch(OwnMembershipMismatch(stored: .invited, section: .leave))),
            (.stored(.banned), .sectionOnly(.leave), .unchanged(.banned)),
            (.stored(.left), .sectionOnly(.join), .mismatch(OwnMembershipMismatch(stored: .left, section: .join))),
            (.stored(.joined), .sectionOnly(.invite), .transition(OwnMembershipTransition(from: .stored(.joined), to: .invited))),
            (.stored(.left), .sectionOnly(.knock), .transition(OwnMembershipTransition(from: .stored(.left), to: .knocked))),
            (.stored(.joined), .memberEvent(.left), .transition(OwnMembershipTransition(from: .stored(.joined), to: .left))),
            (.stored(.left), .memberEvent(.left), .unchanged(.left)),
        ]

        // Act
        let decisions = cases.map { OwnMembershipMachine.decide(prior: $0.0, evidence: $0.1) }

        // Assert
        #expect(decisions == cases.map(\.2))
    }
}
