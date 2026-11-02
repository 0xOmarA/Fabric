import FabricAPI
import FabricCore
import FabricJSON
import FabricProtocol
import FabricStore
@testable import FabricSync
import FabricTestScratchTesting
import Testing

/// A `state_after` block that lags its own timeline (DC 6.10): tuwunel releases a member event's stream position and
/// wakes long polls when it appends the event, and moves the room's current state to it only afterwards, so a sync
/// answered in between carries the event in its timeline and takes `state_after` from the state before it. The block
/// stays the room's state, a complete member list it leaves a member event out of becomes partial, and the room waits
/// for a state refresh, so no encrypted send shares a key with the list that leaves out the member who joined; a member
/// read planned before that delta never completes the list.
@Suite(.scratchDirectory)
struct LaggingStateAfterTests {
    /// Bob's join in both the timeline and the block leaves the list complete; Carol's join in the timeline of a delta
    /// whose block lacks it marks the list partial, and Carol's key stays absent from the state, which the block decides.
    @Test func aStateAfterWithoutItsTimelinesJoinMarksTheMemberListPartial() async throws {
        // Arrange
        let harness = try await RoomStateHarness.make()
        try await harness.apply(try RoomEvents.join(RoomEvents.fullSnapshot(try RoomEvents.baseRoom(encryption: true))))
        let joined = Completeness.complete(asOf: try await harness.commit())
        let bob = try Self.join("@bob:example.org", id: "$bob")
        let carol = try Self.join("@carol:example.org", id: "$carol")

        // Act
        try await harness.apply(try RoomEvents.join(RoomEvents.after([bob]), timeline: [bob]))
        let reflected = try await harness.meta(RoomEvents.room)
        try await harness.apply(try RoomEvents.join(RoomEvents.after([]), timeline: [carol]))
        let lagging = try await harness.meta(RoomEvents.room)
        let rows = try await harness.stateRows(RoomEvents.room)

        // Assert
        guard case .known(let kept) = reflected, case .known(let lowered) = lagging else {
            Issue.record("the room has no metadata: \(reflected), \(lagging)")
            return
        }
        #expect(kept.memberCoverage == joined)
        #expect(lowered.memberCoverage == .partial(.partialData))
        #expect(rows.contains("m.room.member|@bob:example.org -> $bob valid streamDelta"))
        #expect(!rows.contains { $0.hasPrefix("m.room.member|@carol:example.org") })
    }

    /// The timeline carries Alice's leave while the block still holds her earlier join, as the same server sends a
    /// rejoin's or a leave's block: the list becomes partial, and Alice's key keeps the block's event.
    @Test func aStateAfterHoldingAnEarlierEventOfTheKeyMarksTheMemberListPartial() async throws {
        // Arrange
        let harness = try await RoomStateHarness.make()
        try await harness.apply(try RoomEvents.join(RoomEvents.fullSnapshot(try RoomEvents.baseRoom(encryption: true))))
        let earlier = try RoomEvents.state("m.room.member", "@alice:example.org", #"{"membership":"join","displayname":"Alice"}"#, id: "$alice")
        let left = try RoomEvents.state("m.room.member", "@alice:example.org", #"{"membership":"leave"}"#, id: "$aliceLeft")

        // Act
        try await harness.apply(try RoomEvents.join(RoomEvents.after([earlier]), timeline: [left]))
        let presence = try await harness.meta(RoomEvents.room)
        let rows = try await harness.stateRows(RoomEvents.room)

        // Assert
        guard case .known(let meta) = presence else {
            Issue.record("the room has no metadata: \(presence)")
            return
        }
        #expect(meta.memberCoverage == .partial(.partialData))
        #expect(rows.contains("m.room.member|@alice:example.org -> $alice valid streamDelta"))
    }

    /// The timeline carries Alice's leave, Bob's ban, the join of Carol, whom the store holds invited, and the ban of
    /// Dave, who had left, while the block lacks all four: no member row changes, since the block decides the state, and
    /// the outcome reports Alice's and Bob's departures, for which EI retires the room's session as for departures the
    /// block carries (S5), and neither Carol's join nor Dave's ban, which take nobody out of the room's key recipients.
    @Test func aLeaveOrBanOnlyTheTimelineCarriesIsReportedAsADeparture() async throws {
        // Arrange
        let harness = try await RoomStateHarness.make()
        let bob = try Self.join("@bob:example.org", id: "$bob")
        let invited = try RoomEvents.state("m.room.member", "@carol:example.org", #"{"membership":"invite"}"#, id: "$carolInvited")
        let gone = try RoomEvents.state("m.room.member", "@dave:example.org", #"{"membership":"leave"}"#, id: "$daveLeft", sender: "@dave:example.org")
        try await harness.apply(try RoomEvents.join(RoomEvents.fullSnapshot(try RoomEvents.baseRoom(encryption: true) + [bob, invited, gone])))
        let left = try RoomEvents.state("m.room.member", "@alice:example.org", #"{"membership":"leave"}"#, id: "$aliceLeft", sender: "@alice:example.org")
        let banned = try RoomEvents.state("m.room.member", "@bob:example.org", #"{"membership":"ban"}"#, id: "$bobBanned", sender: "@alice:example.org")
        let carol = try Self.join("@carol:example.org", id: "$carol")
        let daveBanned = try RoomEvents.state("m.room.member", "@dave:example.org", #"{"membership":"ban"}"#, id: "$daveBanned", sender: "@alice:example.org")

        // Act
        let outcome = try await harness.apply(try RoomEvents.join(RoomEvents.after([]), timeline: [left, banned, carol, daveBanned]))

        // Assert
        #expect(outcome.memberChanges == [])
        #expect(
            outcome.laggingDepartures == [
                MemberChange(user: try UserId("@alice:example.org"), before: .present(.join), after: .present(.leave)),
                MemberChange(user: try UserId("@bob:example.org"), before: .present(.join), after: .present(.ban)),
            ])
    }

    /// The account's own member event outside the block leaves the list complete: the own membership has its own read
    /// back when the section contradicts it (DC 9.1), and the account is a member of every list it reads.
    @Test func theOwnMemberEventOutsideTheBlockLeavesTheListComplete() async throws {
        // Arrange
        let harness = try await RoomStateHarness.make()
        try await harness.apply(try RoomEvents.join(RoomEvents.fullSnapshot(try RoomEvents.baseRoom(encryption: true))))
        let joined = Completeness.complete(asOf: try await harness.commit())
        let renamed = try RoomEvents.state(
            "m.room.member", "@me:example.org", #"{"membership":"join","displayname":"Renamed"}"#, id: "$meRenamed", sender: "@me:example.org")

        // Act
        try await harness.apply(try RoomEvents.join(RoomEvents.after([]), timeline: [renamed]))
        let presence = try await harness.meta(RoomEvents.room)

        // Assert
        guard case .known(let meta) = presence else {
            Issue.record("the room has no metadata: \(presence)")
            return
        }
        #expect(meta.memberCoverage == joined)
    }

    /// A complete snapshot applied in state parts: the final part's block holds only the account's own member event,
    /// and its timeline carries Alice's new join, which an earlier part wrote to her key. The final part leaves the list
    /// complete: the stored key holds the timeline's event.
    @Test func aFinalPartWhoseTimelinesMemberAnEarlierPartWroteLeavesTheListComplete() async throws {
        // Arrange
        let harness = try await RoomStateHarness.make()
        try await harness.apply(try RoomEvents.join(RoomEvents.fullSnapshot(try RoomEvents.baseRoom(encryption: true))))
        let scope = SnapshotScope.complete(types: StateTypeSelection(types: .all, members: .complete))
        let nonMember = try RoomEvents.baseRoom(encryption: true).filter { !["$alice", "$me"].contains($0.eventIdText) }
        let alice = try RoomEvents.state("m.room.member", "@alice:example.org", #"{"membership":"join"}"#, id: "$alice2")
        let parts = [
            RoomStatePart(room: RoomEvents.room, membership: .join, index: 0, events: .roomState(nonMember), othersReceipts: []),
            RoomStatePart(room: RoomEvents.room, membership: .join, index: 1, events: .roomState([alice]), othersReceipts: []),
        ]
        let final = try RoomEvents.join(
            .after(
                StateBlock(
                    events: [try RoomEvents.state("m.room.member", "@me:example.org", #"{"membership":"join"}"#, id: "$me2", sender: "@me:example.org")]),
                scope: scope), timeline: [alice])

        // Act
        try await harness.apply(parts[0], scope: scope)
        try await harness.apply(parts[1], scope: scope)
        try await harness.apply(final)
        let presence = try await harness.meta(RoomEvents.room)
        let commit = try await harness.commit()

        // Assert
        guard case .known(let meta) = presence else {
            Issue.record("the room has no metadata: \(presence)")
            return
        }
        #expect(meta.memberCoverage == .complete(asOf: commit))
    }

    /// The final part of a delta applied in state parts finds the list partial, which its first part marked, and still
    /// reports what the delta shows of it, which decides the coverage the engine restores from before the parts
    /// (DC 6.7): Bob's join in the timeline, which the first part wrote to his key, is `consistent`; Carol's, which no
    /// part wrote, is `stale`. Neither final part writes coverage, so the list stays partial.
    @Test func aFinalPartReportsATimelineJoinNoPartWroteWhileTheListIsPartial() async throws {
        // Arrange
        let harness = try await RoomStateHarness.make()
        try await harness.apply(try RoomEvents.join(RoomEvents.fullSnapshot(try RoomEvents.baseRoom(encryption: true))))
        let bob = try Self.join("@bob:example.org", id: "$bob")
        let carol = try Self.join("@carol:example.org", id: "$carol")
        let dave = try Self.join("@dave:example.org", id: "$dave")

        // Act
        _ = try await harness.apply(RoomStatePart(room: RoomEvents.room, membership: .join, index: 0, events: .roomState([bob]), othersReceipts: []), scope: .delta)
        let written = try await harness.apply(try RoomEvents.join(RoomEvents.after([]), timeline: [bob]))
        _ = try await harness.apply(RoomStatePart(room: RoomEvents.room, membership: .join, index: 0, events: .roomState([dave]), othersReceipts: []), scope: .delta)
        let lagging = try await harness.apply(try RoomEvents.join(RoomEvents.after([]), timeline: [carol]))
        let presence = try await harness.meta(RoomEvents.room)

        // Assert
        guard case .known(let meta) = presence else {
            Issue.record("the room has no metadata: \(presence)")
            return
        }
        #expect(written.memberList == .consistent)
        #expect(lagging.memberList == .stale)
        #expect(meta.memberCoverage == .partial(.partialData))
    }

    /// A send's member read is planned while the list is complete, at the position before Carol's join; the delta that
    /// carries her join only in its timeline lands before the read's answer, which lists Alice and the account (tuwunel
    /// answers `/members?at=` with the state before the next event). The answer is not applied and the list stays
    /// partial; a read planned after the delta completes it, with Carol.
    @Test func aMemberReadPlannedBeforeALaggingJoinLeavesACompleteListPartial() async throws {
        // Arrange
        let harness = try await RoomStateHarness.make()
        try await harness.apply(try RoomEvents.join(RoomEvents.fullSnapshot(try RoomEvents.baseRoom(encryption: true))))
        let early = try await Self.plannedMemberRead(harness)
        let carol = try Self.join("@carol:example.org", id: "$carol")
        try await harness.apply(try RoomEvents.join(RoomEvents.after([]), timeline: [carol]))
        let late = try await Self.plannedMemberRead(harness)
        let beforeTheJoin = Self.members(of: try RoomEvents.baseRoom(encryption: true))

        // Act
        try await Self.applyMemberRead(beforeTheJoin, fetch: early, harness)
        let refused = try await harness.meta(RoomEvents.room)
        try await Self.applyMemberRead(beforeTheJoin + [carol], fetch: late, harness)
        let applied = try await harness.meta(RoomEvents.room)
        let commit = try await harness.commit()
        let rows = try await harness.stateRows(RoomEvents.room)

        // Assert
        guard case .known(let kept) = refused, case .known(let completed) = applied else {
            Issue.record("the room has no metadata: \(refused), \(applied)")
            return
        }
        #expect(kept.memberCoverage == .partial(.partialData))
        #expect(completed.memberCoverage == .complete(asOf: commit))
        #expect(rows.contains("m.room.member|@carol:example.org -> $carol valid snapshot"))
    }

    /// The same read in a room whose member list was partial already (lazy-loaded members): the delta that carries
    /// Carol's join only in its timeline marks the list partial again at its own commit, so the read planned before it
    /// does not complete the list without Carol.
    @Test func aMemberReadPlannedBeforeALaggingJoinLeavesAPartialListPartial() async throws {
        // Arrange
        let harness = try await RoomStateHarness.make()
        let lazy = RoomStateUpdate.after(
            StateBlock(events: try RoomEvents.baseRoom(encryption: true)), scope: .complete(types: StateTypeSelection(types: .all, members: .lazy)))
        try await harness.apply(try RoomEvents.join(lazy))
        let partial = try await harness.meta(RoomEvents.room)
        let early = try await Self.plannedMemberRead(harness)
        try await harness.apply(try RoomEvents.join(RoomEvents.after([]), timeline: [try Self.join("@carol:example.org", id: "$carol")]))

        // Act
        try await Self.applyMemberRead(Self.members(of: try RoomEvents.baseRoom(encryption: true)), fetch: early, harness)
        let presence = try await harness.meta(RoomEvents.room)

        // Assert
        guard case .known(let before) = partial, case .known(let meta) = presence else {
            Issue.record("the room has no metadata: \(partial), \(presence)")
            return
        }
        #expect(before.memberCoverage == .partial(.partialData))
        #expect(meta.memberCoverage == .partial(.partialData))
    }

    /// The same delta in a room confirmed unencrypted, which shares no key: its member list becomes partial, but its state
    /// keeps its coverage and no refresh is asked for, so a large public room is not read again whole for each delta whose
    /// `state_after` disagrees with its timeline. In the encrypted room the state is stale and the refresh is asked for.
    @Test func aLaggingJoinWaitsForARefreshOnlyInARoomThatMayBeEncrypted() async throws {
        // Arrange
        let plain = try await RoomStateHarness.make()
        let encrypted = try await RoomStateHarness.make()
        try await plain.apply(try RoomEvents.join(RoomEvents.fullSnapshot(try RoomEvents.baseRoom(encryption: false))))
        try await encrypted.apply(try RoomEvents.join(RoomEvents.fullSnapshot(try RoomEvents.baseRoom(encryption: true))))
        let plainJoined = try await plain.commit()
        let carol = try Self.join("@carol:example.org", id: "$carol")
        let lagging = try RoomEvents.join(RoomEvents.after([]), timeline: [carol])

        // Act
        let plainOutcome = try await plain.apply(lagging)
        let encryptedOutcome = try await encrypted.apply(lagging)
        let lagged = try await encrypted.commit()
        let plainPresence = try await plain.meta(RoomEvents.room)
        let encryptedPresence = try await encrypted.meta(RoomEvents.room)

        // Assert
        guard case .known(let plainMeta) = plainPresence, case .known(let encryptedMeta) = encryptedPresence else {
            Issue.record("the room has no metadata: \(plainPresence), \(encryptedPresence)")
            return
        }
        #expect(plainMeta.memberCoverage == .partial(.partialData))
        #expect(plainMeta.stateCoverage == .full(asOf: plainJoined))
        #expect(plainOutcome.refresh == .notNeeded)
        #expect(encryptedMeta.stateCoverage == .stale(.laggingStateAfter, since: lagged))
        #expect(encryptedOutcome.refresh == .needed)
    }

    /// The same delta's history visibility in the room confirmed unencrypted: the timeline changes it to `joined` while
    /// the block lacks the change. The room waits for a refresh, since nothing else corrects the old visibility before the
    /// room turns encrypted and the visibility decides its first sessions.
    @Test func aLaggingHistoryVisibilityWaitsForARefreshInARoomConfirmedUnencrypted() async throws {
        // Arrange
        let plain = try await RoomStateHarness.make()
        try await plain.apply(try RoomEvents.join(RoomEvents.fullSnapshot(try RoomEvents.baseRoom(encryption: false))))
        let joined = try await plain.commit()
        let changed = try RoomEvents.state("m.room.history_visibility", "", #"{"history_visibility":"joined"}"#, id: "$visibilityChanged")

        // Act
        let outcome = try await plain.apply(try RoomEvents.join(RoomEvents.after([]), timeline: [changed]))
        let lagged = try await plain.commit()
        let presence = try await plain.meta(RoomEvents.room)

        // Assert
        guard case .known(let meta) = presence else {
            Issue.record("the room has no metadata: \(presence)")
            return
        }
        #expect(outcome.refresh == .needed)
        #expect(meta.stateCoverage == .stale(.laggingStateAfter, since: lagged))
        #expect(meta.memberCoverage == .complete(asOf: joined))
    }

    /// In the room confirmed unencrypted, a complete snapshot fetched outside the stream before the delta that carries
    /// Carol's join only in its timeline (the delta marks only the member list partial there) leaves the list partial; one
    /// fetched after the delta completes it.
    @Test func aSnapshotFetchedBeforeALaggingJoinLeavesAnUnencryptedRoomsListPartial() async throws {
        // Arrange
        let plain = try await RoomStateHarness.make()
        let base = try RoomEvents.baseRoom(encryption: false)
        try await plain.apply(try RoomEvents.join(RoomEvents.fullSnapshot(base)))
        let early = try await plain.commit()
        let carol = try Self.join("@carol:example.org", id: "$carol")
        try await plain.apply(try RoomEvents.join(RoomEvents.after([]), timeline: [carol]))
        let late = try await plain.commit()

        // Act
        try await plain.apply(try RoomEvents.join(RoomEvents.fullSnapshot(base)), from: .fetchedSnapshot(issuedAt: early))
        let held = try await plain.meta(RoomEvents.room)
        try await plain.apply(try RoomEvents.join(RoomEvents.fullSnapshot(base + [carol])), from: .fetchedSnapshot(issuedAt: late))
        let completed = try await plain.meta(RoomEvents.room)
        let commit = try await plain.commit()

        // Assert
        guard case .known(let kept) = held, case .known(let after) = completed else {
            Issue.record("the room has no metadata: \(held), \(completed)")
            return
        }
        #expect(kept.memberCoverage == .partial(.partialData))
        #expect(after.memberCoverage == .complete(asOf: commit))
    }

    /// A skeleton's block (the summary types, members lazy-loaded) of an encrypted room carries only the member events of
    /// the timeline's senders: Alice's invite of Carol, who sent nothing, has no member event of Carol's in the block by
    /// request. The room asks for no refresh and keeps the skeleton's coverage; its member list is partial as any lazy
    /// list is.
    @Test func aLazyBlockWithoutTheMemberEventOfANonSenderAsksForNoRefresh() async throws {
        // Arrange
        let harness = try await RoomStateHarness.make()
        let invite = try RoomEvents.state("m.room.member", "@carol:example.org", #"{"membership":"invite"}"#, id: "$carolInvited")

        // Act
        let outcome = try await harness.apply(try RoomEvents.join(Self.skeleton(try RoomEvents.baseRoom(encryption: true)), timeline: [invite]))
        let commit = try await harness.commit()
        let presence = try await harness.meta(RoomEvents.room)

        // Assert
        guard case .known(let meta) = presence else {
            Issue.record("the room has no metadata: \(presence)")
            return
        }
        #expect(outcome.refresh == .notNeeded)
        #expect(meta.stateCoverage == .summaryTypes(asOf: commit))
        #expect(meta.memberCoverage == .partial(.partialData))
    }

    /// The same skeleton whose timeline carries Dave's join, sent by Dave, while the block lacks Dave's member event: a
    /// lazy-loaded block carries the member events of the timeline's senders, so this one lags, and the room waits for a
    /// refresh.
    @Test func aLazyBlockWithoutTheMemberEventOfASenderWaitsForARefresh() async throws {
        // Arrange
        let harness = try await RoomStateHarness.make()
        let dave = try Self.join("@dave:example.org", id: "$dave")

        // Act
        let outcome = try await harness.apply(try RoomEvents.join(Self.skeleton(try RoomEvents.baseRoom(encryption: true)), timeline: [dave]))
        let commit = try await harness.commit()
        let presence = try await harness.meta(RoomEvents.room)

        // Assert
        guard case .known(let meta) = presence else {
            Issue.record("the room has no metadata: \(presence)")
            return
        }
        #expect(outcome.refresh == .needed)
        #expect(meta.stateCoverage == .stale(.laggingStateAfter, since: commit))
    }

    /// `state_after` as the skeleton filter asks for it: the summary types, members lazy-loaded (DC 6.2).
    private static func skeleton(_ events: [Decoded<TimelineEvent>]) -> RoomStateUpdate {
        .after(StateBlock(events: events), scope: .complete(types: StateTypeSelection(types: .listed(SyncFilterLimits.skeletonTypes), members: .lazy)))
    }

    /// A member read of the room planned now, as a send's `awaitPrerequisites` plans it: the room's epochs and the commit
    /// of the planning transaction.
    private static func plannedMemberRead(_ harness: RoomStateHarness) async throws -> MemberFetch {
        try await harness.write { txn throws(StoreFailure) -> MemberFetch in
            guard let capture = try MemberCapture.read(try txn.intern(RoomEvents.room), in: txn) else {
                throw .constraint(ConstraintName(kind: .storeInvariant, detail: "the room has no metadata"))
            }
            return MemberFetch(at: nil, issuedAt: try PendingCommit.read(in: txn), capture: capture)
        }
    }

    /// Records the answer `events` of the member read `fetch` as the send's `fetchMembers` step does.
    private static func applyMemberRead(_ events: [Decoded<TimelineEvent>], fetch: MemberFetch, _ harness: RoomStateHarness) async throws {
        let received = events.map { ReceivedEvent(event: $0) }
        try await harness.write { txn throws(StoreFailure) in
            try MemberListApply.apply(received, room: RoomEvents.room, fetch: fetch, in: &txn)
        }
    }

    /// The member events of `events`.
    private static func members(of events: [Decoded<TimelineEvent>]) -> [Decoded<TimelineEvent>] {
        events.filter { decoded in
            guard case .valid(let event, _) = decoded else {
                return false
            }
            return event.type.rawValue == "m.room.member"
        }
    }

    /// The join of `user`, sent by `user`.
    private static func join(_ user: String, id: String) throws -> Decoded<TimelineEvent> {
        try RoomEvents.state("m.room.member", user, #"{"membership":"join"}"#, id: id, sender: user)
    }
}
