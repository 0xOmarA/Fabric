import FabricCore
import FabricJSON
import FabricProtocol
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Testing

/// `RoomFacts`, DC's implementation of `RoomFactsSource` (backbone 5.5, 10.2; DC 9.3; EI 1.17).
@Suite(.scratchDirectory)
struct RoomFactsTests {
    /// Recipients are the joined members plus the invited ones, except when history visibility is `joined`
    /// (EI 1.17; `history_visibility.md`).
    @Test func recipientsIncludeInvitedUnlessHistoryVisibilityIsJoined() async throws {
        // Arrange
        let harness = try await RoomStateHarness.make()
        let carol = try RoomEvents.state("m.room.member", "@carol:example.org", #"{"membership":"invite"}"#, id: "$carol")
        try await harness.apply(try RoomEvents.join(RoomEvents.fullSnapshot(try RoomEvents.baseRoom() + [carol])))
        let facts = harness.facts
        let room = RoomEvents.room

        // Act
        let shared = try await harness.read { txn throws(StoreFailure) in try facts.recipients(of: room, in: txn) }
        try await harness.apply(
            try RoomEvents.join(
                RoomEvents.after([try RoomEvents.state("m.room.history_visibility", "", #"{"history_visibility":"joined"}"#, id: "$joinedOnly")])))
        let joinedOnly = try await harness.read { txn throws(StoreFailure) in try facts.recipients(of: room, in: txn) }

        // Assert
        let joined = [try UserId("@alice:example.org"), try UserId("@me:example.org")]
        #expect(shared == .known(RecipientSet(joined: joined, invited: [try UserId("@carol:example.org")], invitedPolicy: .included(.shared))))
        #expect(joinedOnly == .known(RecipientSet(joined: joined, invited: [], invitedPolicy: .excludedByJoinedVisibility)))
    }

    /// While the member list is partial (a lazy skeleton), recipients are unknown, so no encrypted send can
    /// use an incomplete list (C17).
    @Test func recipientsAreUnknownWhileTheMemberListIsPartial() async throws {
        // Arrange
        let harness = try await RoomStateHarness.make()
        let skeleton = try RoomEvents.join(
            .after(
                StateBlock(events: try RoomEvents.baseRoom()),
                scope: .complete(types: StateTypeSelection(types: .listed(try SummaryStateTypes.types.map { try EventType($0) }), members: .lazy))))
        let facts = harness.facts
        let room = RoomEvents.room

        // Act
        try await harness.apply(skeleton, from: .stream(.skeleton(.initialLogin)))
        let recipients = try await harness.read { txn throws(StoreFailure) in try facts.recipients(of: room, in: txn) }
        let presence = try await harness.meta(room)

        // Assert
        #expect(recipients == .unknown(.partialData))
        guard case .known(let meta) = presence, case .summaryTypes = meta.stateCoverage else {
            Issue.record("expected summary coverage, got \(presence)")
            return
        }
        #expect(meta.memberCoverage == .partial(.partialData))
    }

    /// A room the store never saw is unknown in every fact, never absent or unencrypted (backbone 5.5, C86).
    @Test func unseenRoomFactsAreUnknownNotAbsent() async throws {
        // Arrange
        let harness = try await RoomStateHarness.make()
        let facts = harness.facts
        let room = try RoomId("!never:example.org")

        // Act
        let read = try await harness.read { txn throws(StoreFailure) in
            UnseenFacts(
                encryption: try facts.encryption(of: room, in: txn), visibility: try facts.historyVisibility(of: room, in: txn),
                membership: try facts.ownMembership(of: room, in: txn), version: try facts.roomVersion(of: room, in: txn),
                members: try facts.members(of: room, in: txn))
        }

        // Assert
        #expect(read.encryption == .unknown)
        #expect(read.visibility == .unknown(.notYetLoaded))
        #expect(read.membership == .unknown(.notYetLoaded))
        #expect(read.version == .unknown(.notYetLoaded))
        #expect(read.members == MemberSet(members: [], completeness: .partial(.notYetLoaded)))
    }

    /// Summary coverage confirms the absence of a summary type and of nothing else, member keys of a lazy
    /// skeleton included; a known room version is read from the create event (DC 6.7).
    @Test func summaryCoverageConfirmsAbsenceOnlyOfSummaryTypes() async throws {
        // Arrange
        let harness = try await RoomStateHarness.make()
        let skeleton = try RoomEvents.join(
            .after(
                StateBlock(events: try RoomEvents.baseRoom().filter { $0.eventIdText != "$visibility" && $0.eventIdText != "$custom" }),
                scope: .complete(types: StateTypeSelection(types: .listed(try SummaryStateTypes.types.map { try EventType($0) }), members: .lazy))))
        let facts = harness.facts
        let room = RoomEvents.room

        // Act
        try await harness.apply(skeleton, from: .stream(.skeleton(.initialLogin)))
        let read = try await harness.read { txn throws(StoreFailure) in
            SummaryFacts(
                visibility: try facts.historyVisibility(of: room, in: txn),
                custom: try facts.state("org.example.custom", stateKey: "k", of: room, in: txn).absence,
                member: try facts.state("m.room.member", stateKey: "@nobody:example.org", of: room, in: txn).absence,
                version: try facts.roomVersion(of: room, in: txn), encryption: try facts.encryption(of: room, in: txn))
        }

        // Assert
        #expect(read.visibility == .confirmedAbsent)
        #expect(read.custom == .unknown(.partialData))
        #expect(read.member == .unknown(.partialData))
        #expect(read.version == .known(.known(.v11)))
        guard case .unencrypted(let confirmation) = read.encryption else {
            Issue.record("expected the skeleton to confirm the room unencrypted, got \(read.encryption)")
            return
        }
        #expect(confirmation.evidence == .initialSyncSnapshot)
    }
}

/// The facts of a room the store never saw.
private struct UnseenFacts: Sendable {
    /// Encryption.
    let encryption: RoomEncryption
    /// History visibility.
    let visibility: Knowledge<HistoryVisibility>
    /// Own membership.
    let membership: Knowledge<OwnMembershipFact>
    /// Room version.
    let version: Knowledge<RoomVersion>
    /// Members.
    let members: MemberSet
}

/// The facts of a room with summary coverage.
private struct SummaryFacts: Sendable {
    /// History visibility.
    let visibility: Knowledge<HistoryVisibility>
    /// What a missing custom key means.
    let custom: StateKeyAbsence?
    /// What a missing member key means.
    let member: StateKeyAbsence?
    /// Room version.
    let version: Knowledge<RoomVersion>
    /// Encryption.
    let encryption: RoomEncryption
}
