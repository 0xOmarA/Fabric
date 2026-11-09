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

    /// A request to join that another user answered with a leave over the knock is refused (`knockRefused`, DESIGN
    /// 3.16.2), whether the leave's `unsigned.prev_content` states the knock or the server left it out and only the store
    /// held the knock (`KnockRefusals`); `knockRefusal` names who refused it. A request the account withdrew itself, an
    /// invitation rescinded the same way (stated or held by the store), a room still knocked on, and a refusal the account
    /// answered with a new request it then withdrew are not.
    @Test func knockRefusedWhenAnotherUserLeftTheKnockWithOrWithoutPrevContent() async throws {
        // Arrange
        let harness = try await RoomStateHarness.make()
        let facts = harness.facts
        let refused = try RoomId("!refused:example.org")
        let withdrawn = try RoomId("!withdrawn:example.org")
        let rescinded = try RoomId("!rescinded:example.org")
        let pending = try RoomId("!pending:example.org")
        let unstated = try RoomId("!unstated:example.org")
        let unstatedInvite = try RoomId("!unstatedinvite:example.org")
        let askedAgain = try RoomId("!askedagain:example.org")
        for room in [refused, withdrawn, pending, unstated, askedAgain] {
            try await harness.apply(try RoomEvents.delta(.knock(try Self.ownStripped("knock", sender: "@me:example.org")), RoomEvents.after([]), in: room))
        }
        for room in [rescinded, unstatedInvite] {
            try await harness.apply(
                try RoomEvents.delta(.invite(try Self.ownStripped("invite", sender: "@alice:example.org")), RoomEvents.after([]), in: room))
        }

        // Act
        let leaves: [(RoomId, String, String?)] = [
            (refused, "@alice:example.org", "knock"), (withdrawn, "@me:example.org", "knock"), (rescinded, "@alice:example.org", "invite"),
            (unstated, "@alice:example.org", nil), (unstatedInvite, "@alice:example.org", nil), (askedAgain, "@alice:example.org", nil),
        ]
        for (room, sender, previous) in leaves {
            try await harness.apply(try RoomEvents.delta(.leave, RoomEvents.after([try Self.ownLeave(in: room, sender: sender, over: previous)]), in: room))
        }
        let refusedBeforeAskingAgain = try await harness.read { txn throws(StoreFailure) in try facts.knockRefused(of: askedAgain, in: txn) }
        try await harness.apply(try RoomEvents.delta(.knock(try Self.ownStripped("knock", sender: "@me:example.org")), RoomEvents.after([]), in: askedAgain))
        try await harness.apply(
            try RoomEvents.delta(.leave, RoomEvents.after([try Self.ownLeave(in: askedAgain, sender: "@me:example.org", over: nil, id: "again")]), in: askedAgain))
        let read = try await harness.read { txn throws(StoreFailure) in
            try [refused, withdrawn, rescinded, pending, unstated, unstatedInvite, askedAgain].map { room throws(StoreFailure) in
                try facts.knockRefused(of: room, in: txn)
            }
        }
        let refusers = try await harness.read { txn throws(StoreFailure) in
            [try facts.knockRefusal(of: refused, in: txn), try facts.knockRefusal(of: unstated, in: txn)]
        }

        // Assert
        #expect(read == [true, false, false, false, true, false, false])
        #expect(refusedBeforeAskingAgain)
        #expect(refusers == [try UserId("@alice:example.org"), try UserId("@alice:example.org")])
    }

    /// The account's own member event of a knock or invite section's stripped state, with `membership`, sent by `sender`.
    private static func ownStripped(_ membership: String, sender: String) throws -> StrippedRoomState {
        StrippedRoomState(events: [
            Decoded<StrippedStateEvent>.decode(
                from: try JSONDocument.parse(
                    Array(#"{"type":"m.room.member","state_key":"@me:example.org","sender":"\#(sender)","content":{"membership":"\#(membership)"}}"#.utf8)
                ).root)
        ])
    }

    /// The account's own `leave` in `room`, sent by `sender`, its `unsigned.prev_content` stating `previous` when given;
    /// `id` tells a second leave in the same room apart.
    private static func ownLeave(in room: RoomId, sender: String, over previous: String?, id: String = "") throws -> Decoded<TimelineEvent> {
        let unsigned = previous.map { #","unsigned":{"prev_content":{"membership":"\#($0)"}}"# } ?? ""
        return try RoomEvents.decode(
            """
            {"event_id":"$leave\(id)-\(room.rawValue.dropFirst())","type":"m.room.member","state_key":"@me:example.org",\
            "sender":"\(sender)","origin_server_ts":1700000000000,"content":{"membership":"leave"}\(unsigned)}
            """, in: room)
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
