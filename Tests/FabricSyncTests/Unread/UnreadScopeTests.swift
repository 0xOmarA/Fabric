import FabricCore
import FabricJSON
import FabricProtocol
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Testing

/// Uncertainty, threads, the cap, push-rule changes, the marked-unread flag, membership and the own-join term
/// of the counts (DC 11.3, 11.4, 4.2; U3, U6, U7, U13).
@Suite(.scratchDirectory)
struct UnreadScopeTests {
    /// The room every test uses.
    static let room = try! RoomId("!scopes:example.org")

    /// A limited batch leaves a gap after the read position: the count is a lower bound naming the gap, and
    /// filling the gap makes it exact with the gap's events counted (U6).
    @Test func limitedBatchMakesCountsALowerBoundUntilTheGapIsFilled() async throws {
        // Arrange
        let fixture = try await UnreadFixture.make()
        try await fixture.join(Self.room)
        try await fixture.sync(Self.room, [.message("$g1")], edges: try UnreadEdges.first())
        let limited = try await fixture.sync(
            Self.room, [.message("$g4")], edges: try UnreadEdges.next(since: 1, limit: 1, limited: .limited, prevBatch: 3))
        let gap = try #require(limited.gapsPlaced.first?.gap)
        let during = try await fixture.mainCounts(Self.room)

        // Act
        try await fixture.fillGap(Self.room, with: [.message("$g2"), .message("$g3")])
        let after = try await fixture.mainCounts(Self.room)

        // Assert
        #expect(during.unread == .atLeast(2, UnreadUncertainty(causes: [.gap(gap)])))
        #expect(after.unread == .exact(4))
        #expect(try await fixture.auditMatches(Self.room))
    }

    /// An undecryptable event counts by its envelope (it notifies as an encrypted message in a two-member
    /// room) and flags the count; once it decrypts as a notice it still counts but no longer notifies (U7,
    /// attack R1-B13).
    @Test func undecryptableEventCountsByItsEnvelopeUntilItDecrypts() async throws {
        // Arrange
        let fixture = try await UnreadFixture.make()
        try await fixture.join(Self.room)
        try await fixture.sync(Self.room, [.encrypted("$x1")], edges: try UnreadEdges.first())
        let before = try await fixture.mainCounts(Self.room)

        // Act
        try await fixture.decrypt(try EventId("$x1"), in: Self.room, type: "m.room.message", content: #"{"msgtype":"m.notice","body":"bot"}"#)
        let after = try await fixture.mainCounts(Self.room)

        // Assert
        #expect(before.unread == .atLeast(1, UnreadUncertainty(causes: [.undecryptable(count: 1)])))
        #expect(before.notify == .atLeast(1, UnreadUncertainty(causes: [.undecryptable(count: 1)])))
        #expect(after.unread == .exact(1))
        #expect(after.notify == .exact(0))
    }

    /// Thread replies count in their thread and the root in main; the total counts the main timeline alone, since the
    /// user does not follow Alice's thread (R18); a receipt in the thread clears the thread and leaves main as it was
    /// (U3, spec threaded receipts).
    @Test func threadReceiptClearsOnlyItsThread() async throws {
        // Arrange
        let fixture = try await UnreadFixture.make()
        try await fixture.join(Self.room)
        let root = try EventId("$root")
        try await fixture.sync(
            Self.room, [.message("$root"), .threadReply("$t1", root: root), .threadReply("$t2", root: root)], edges: try UnreadEdges.first())
        let rootNid = try await fixture.nid(root)
        guard case .counted(let before) = try await fixture.counts(Self.room) else {
            throw UnreadFixtureError.notCounted
        }

        // Act
        try await fixture.receipt(Self.room, from: UnreadFixture.me, at: try EventId("$t2"), thread: .thread(root))
        guard case .counted(let after) = try await fixture.counts(Self.room) else {
            throw UnreadFixtureError.notCounted
        }

        // Assert
        #expect(before.main.unread == .exact(1))
        #expect(before.threads[rootNid]?.unread == .exact(2))
        #expect(before.total.unread == .exact(1))
        #expect(after.threads[rootNid] == nil)
        #expect(after.main.unread == .exact(1))
        #expect(after.total.unread == .exact(1))
    }

    /// A plain reply in a thread the user follows (they wrote its root) counts in its thread, which its root's bar shows as
    /// new, and never in the room's total (the owner's R18, Slack's rule): the total is the main timeline's count before
    /// and after a receipt in the thread reads it; a thread they do not follow counts in its thread alone too.
    @Test func aPlainReplyInAFollowedThreadNeverCountsInTheTotal() async throws {
        // Arrange
        let fixture = try await UnreadFixture.make()
        try await fixture.join(Self.room)
        let mine = try EventId("$mine")
        let theirs = try EventId("$theirs")
        try await fixture.sync(
            Self.room,
            [
                .message("$mine", from: UnreadFixture.me), .message("$theirs"), .threadReply("$t1", root: mine), .threadReply("$t2", root: mine),
                .threadReply("$t3", root: theirs),
            ], edges: try UnreadEdges.first())
        guard case .counted(let before) = try await fixture.counts(Self.room) else {
            throw UnreadFixtureError.notCounted
        }

        // Act
        try await fixture.receipt(Self.room, from: UnreadFixture.me, at: try EventId("$t2"), thread: .thread(mine))
        guard case .counted(let after) = try await fixture.counts(Self.room) else {
            throw UnreadFixtureError.notCounted
        }

        // Assert
        #expect(before.main.unread == .exact(1))
        #expect(before.total.unread == .exact(1) && before.total.highlight == .exact(0), "\(before.total)")
        let threadCounts = before.threads.values.map(\.unread)
        #expect(threadCounts.count == 2 && threadCounts.contains(.exact(2)) && threadCounts.contains(.exact(1)), "\(before.threads)")
        #expect(after.total.unread == .exact(1))
        #expect(after.threads.values.map(\.unread) == [.exact(1)], "\(after.threads)")
    }

    /// A mention makes the user follow the thread, read or unread: Alice mentions the user in her thread, the user reads
    /// it, and Alice's next plain reply there counts in the thread (its bar's "1 new reply"), not in the room's total.
    @Test func aThreadTheUserWasMentionedInStaysFollowedOnceRead() async throws {
        // Arrange
        let fixture = try await UnreadFixture.make()
        try await fixture.join(Self.room)
        let root = try EventId("$root")
        try await fixture.sync(Self.room, [.message("$root"), UnreadRuleRevisionTests.mentioningReply("$t1", root: root)], edges: try UnreadEdges.first())
        try await fixture.receipt(Self.room, from: UnreadFixture.me, at: try EventId("$t1"))

        // Act
        try await fixture.sync(Self.room, [.threadReply("$t2", root: root)], edges: try UnreadEdges.next(since: 1, limit: 20))
        guard case .counted(let after) = try await fixture.counts(Self.room) else {
            throw UnreadFixtureError.notCounted
        }

        // Assert
        #expect(after.total.unread == .exact(0))
        #expect(after.threads.values.map(\.unread) == [.exact(1)], "\(after.threads)")
    }

    /// A reply that mentions the user counts in the room's total wherever it is, alone of its thread's replies, and
    /// highlights it, until a receipt in its thread reads it (the owner's R18, Slack's rule): Alice's thread holds a plain
    /// reply and one that mentions the user, the main timeline is read; the total is 1 with a highlight, then nothing.
    @Test func aMentioningReplyCountsInTheTotalUntilItsThreadIsRead() async throws {
        // Arrange
        let fixture = try await UnreadFixture.make()
        try await fixture.join(Self.room)
        let root = try EventId("$root")
        try await fixture.sync(
            Self.room, [.message("$root"), .threadReply("$t1", root: root), UnreadRuleRevisionTests.mentioningReply("$t2", root: root)],
            edges: try UnreadEdges.first())
        try await fixture.receipt(Self.room, from: UnreadFixture.me, at: root)
        guard case .counted(let before) = try await fixture.counts(Self.room) else {
            throw UnreadFixtureError.notCounted
        }

        // Act
        try await fixture.receipt(Self.room, from: UnreadFixture.me, at: try EventId("$t2"), thread: .thread(root))
        guard case .counted(let after) = try await fixture.counts(Self.room) else {
            throw UnreadFixtureError.notCounted
        }

        // Assert
        #expect(before.main.unread == .exact(0))
        #expect(before.total.unread == .exact(1) && before.total.highlight == .exact(1), "\(before.total)")
        #expect(before.threads.values.map(\.unread) == [.exact(2)], "\(before.threads)")
        #expect(after.total.unread == .exact(0) && after.total.highlight == .exact(0), "\(after.total)")
        #expect(try await fixture.auditMatches(Self.room))
    }

    /// Once everything is read, nothing is unread anywhere: messages in main, plain replies in a thread the user follows,
    /// a mention in Alice's thread and replies in a thread nobody follows, then a receipt in main and in each thread at
    /// its newest reply: the total, main and every thread count nothing and nothing highlights (the owner's R18).
    @Test func nothingIsUnreadAnywhereOnceEverythingIsRead() async throws {
        // Arrange
        let fixture = try await UnreadFixture.make()
        try await fixture.join(Self.room)
        let mine = try EventId("$mine")
        let hers = try EventId("$hers")
        let lone = try EventId("$lone")
        try await fixture.sync(
            Self.room,
            [
                .message("$mine", from: UnreadFixture.me), .message("$hers"), .message("$lone"), .threadReply("$m1", root: mine),
                .threadReply("$m2", root: mine), UnreadRuleRevisionTests.mentioningReply("$h1", root: hers), .threadReply("$l1", root: lone),
                .threadReply("$l2", root: lone), .message("$newest"),
            ], edges: try UnreadEdges.first())
        guard case .counted(let before) = try await fixture.counts(Self.room) else {
            throw UnreadFixtureError.notCounted
        }

        // Act
        try await fixture.receipt(Self.room, from: UnreadFixture.me, at: try EventId("$newest"))
        try await fixture.receipt(Self.room, from: UnreadFixture.me, at: try EventId("$m2"), thread: .thread(mine))
        try await fixture.receipt(Self.room, from: UnreadFixture.me, at: try EventId("$h1"), thread: .thread(hers))
        try await fixture.receipt(Self.room, from: UnreadFixture.me, at: try EventId("$l2"), thread: .thread(lone))
        guard case .counted(let after) = try await fixture.counts(Self.room) else {
            throw UnreadFixtureError.notCounted
        }

        // Assert
        #expect(before.total.unread == .exact(4) && before.total.highlight == .exact(1), "main 3 and the mention: \(before.total)")
        #expect(after.total.unread == .exact(0) && after.total.highlight == .exact(0), "\(after.total)")
        #expect(after.main.unread == .exact(0))
        #expect(after.threads.isEmpty, "\(after.threads)")
        #expect(try await fixture.auditMatches(Self.room))
    }

    /// More than 1,000 counted events stop the count at 1,000 as a lower bound with no other cause; a further
    /// message keeps it there (DC 11.4).
    @Test func scopeOverTheCapReportsAtLeastAThousand() async throws {
        // Arrange
        let fixture = try await UnreadFixture.make()
        try await fixture.join(Self.room)
        let events = (0..<1_001).map { UnreadEvent.message("$c\($0)") }
        try await fixture.sync(
            Self.room, events, edges: SyncTimelineEdges(limited: .notLimited, prevBatch: nil, requestedLimit: try TimelineLimit(1_100), since: nil, epoch: 1))
        let capped = try await fixture.mainCounts(Self.room)

        // Act
        try await fixture.sync(Self.room, [.message("$c1001")], edges: try UnreadEdges.next(since: 1_001, limit: 20))
        let later = try await fixture.mainCounts(Self.room)

        // Assert
        #expect(capped.unread == .atLeast(1_000, UnreadUncertainty(causes: [])))
        #expect(later.unread == .atLeast(1_000, UnreadUncertainty(causes: [])))
        #expect(try await fixture.auditMatches(Self.room))
    }

    /// A push-rule change recounts nothing in its transaction: the room is flagged `rulesChanged` and keeps its
    /// old notify count; the recount job then applies the new rules (muting the room) and clears the flag
    /// (DC 4.2, attack R1-P6).
    @Test func pushRuleChangeFlagsRoomsAndTheRecountJobAppliesTheNewRules() async throws {
        // Arrange
        let fixture = try await UnreadFixture.make()
        try await fixture.join(Self.room)
        try await fixture.sync(Self.room, [.message("$p1"), .message("$p2")], edges: try UnreadEdges.first())
        try await fixture.setPushRules(#"{"global":{"room":[{"rule_id":"!scopes:example.org","default":false,"enabled":true,"actions":[]}]}}"#)
        let flagged = try await fixture.mainCounts(Self.room)

        // Act
        let recounted = try await fixture.drainRecount()
        let after = try await fixture.mainCounts(Self.room)

        // Assert
        #expect(flagged.notify == .atLeast(2, UnreadUncertainty(causes: [.rulesChanged])))
        #expect(recounted == 1)
        #expect(after.notify == .exact(0))
        #expect(after.unread == .exact(2))
    }

    /// The room's `m.marked_unread` flag is carried with the counts and cleared locally by the account's
    /// unthreaded receipt (U13).
    @Test func markedUnreadFlagFollowsAccountDataAndClearsOnOwnUnthreadedReceipt() async throws {
        // Arrange
        let fixture = try await UnreadFixture.make()
        try await fixture.join(Self.room)
        try await fixture.sync(Self.room, [.message("$u1")], edges: try UnreadEdges.first())
        try await fixture.setRoomAccountData(Self.room, type: "m.marked_unread", content: #"{"unread":true}"#)
        guard case .counted(let marked) = try await fixture.counts(Self.room) else {
            throw UnreadFixtureError.notCounted
        }

        // Act
        try await fixture.receipt(Self.room, from: UnreadFixture.me, at: try EventId("$u1"))
        guard case .counted(let cleared) = try await fixture.counts(Self.room) else {
            throw UnreadFixtureError.notCounted
        }

        // Assert
        #expect(marked.markedUnread == .yes)
        #expect(cleared.markedUnread == .no)
        #expect(cleared.main.unread == .exact(0))
    }

    /// A room the account left has no counts (PN 1.11.1 "Excluded").
    @Test func leavingTheRoomRemovesItsCounts() async throws {
        // Arrange
        let fixture = try await UnreadFixture.make()
        try await fixture.join(Self.room)
        try await fixture.sync(Self.room, [.message("$l1")], edges: try UnreadEdges.first())

        // Act
        try await fixture.applyOwnMembership(.left, room: Self.room)
        let reading = try await fixture.counts(Self.room)

        // Assert
        #expect(reading == .notCounted)
    }

    /// The account's join transition, placed in main, covers the events before it, while a later profile
    /// change does not move the position past events that followed the join (DC 11.3, round 2:
    /// R2-NOTIFICATIONS-01).
    @Test func ownJoinTransitionCoversEventsBeforeItButAProfileChangeDoesNot() async throws {
        // Arrange
        let fixture = try await UnreadFixture.make()
        try await fixture.join(Self.room)
        let join = Self.ownMember("$join", content: #"{"membership":"join"}"#, previous: #""leave""#, replaces: nil)
        let profile = Self.ownMember("$profile", content: #"{"membership":"join","displayname":"New"}"#, previous: #""join""#, replaces: "$join")
        try await fixture.applyState(try RoomEvents.join(RoomEvents.legacy([]), timeline: [try RoomEvents.decode(join.json, in: Self.room)], in: Self.room))
        try await fixture.sync(Self.room, [.message("$j1"), .message("$j2"), join.event], edges: try UnreadEdges.first())

        // Act
        try await fixture.applyState(try RoomEvents.join(RoomEvents.legacy([]), timeline: [try RoomEvents.decode(profile.json, in: Self.room)], in: Self.room))
        try await fixture.sync(Self.room, [.message("$j3"), profile.event, .message("$j4")], edges: try UnreadEdges.next(since: 3, limit: 20))
        let counts = try await fixture.mainCounts(Self.room)
        let position = try await fixture.position(Self.room, scope: .main)

        // Assert
        #expect(counts.unread == .exact(2))
        #expect(position == .at(EffectiveReadPosition(key: try #require(try await fixture.orderKey(of: "$join")), term: .ownJoin(try await fixture.nid(try EventId("$join"))))))
    }

    /// A join a lazy server delivered without the user's member event (the membership read back, DC 9.1) leaves the
    /// room's state without an own member key, so the join a page or batch places later is not the term yet; the
    /// member list naming it afterwards writes only state, and that write moves the position to the join, as a
    /// rebuild reads it (DC 11.3, 11.4; W13.1's lazy-everywhere sweep, BB-A9).
    @Test func ownMemberStateWrittenAfterItsJoinWasPlacedMovesThePositionToTheJoin() async throws {
        // Arrange
        let fixture = try await UnreadFixture.make()
        try await fixture.applyOwnMembership(.joined, room: Self.room)
        let others = try UnreadFixture.baseState(of: Self.room).filter { decoded in
            guard case .valid(let event, _) = decoded else {
                return true
            }
            return event.eventId.rawValue != "$me-\(Self.room.rawValue)"
        }
        try await fixture.applyState(try RoomEvents.join(RoomEvents.fullSnapshot(others), in: Self.room))
        let invite = Self.ownMember("$invite", content: #"{"membership":"invite"}"#, previous: nil, replaces: nil)
        let join = Self.ownMember("$join", content: #"{"membership":"join"}"#, previous: #""invite""#, replaces: nil)
        try await fixture.sync(Self.room, [.message("$s1"), invite.event, join.event, .message("$s2"), .message("$s3")], edges: try UnreadEdges.first())
        let before = try await fixture.mainCounts(Self.room)

        // Act
        try await fixture.applyState(try RoomEvents.join(RoomEvents.legacy([try RoomEvents.decode(join.json, in: Self.room)]), in: Self.room))
        let after = try await fixture.mainCounts(Self.room)
        let position = try await fixture.position(Self.room, scope: .main)

        // Assert
        #expect(before.unread == .exact(3))
        #expect(after.unread == .exact(2))
        #expect(position == .at(EffectiveReadPosition(key: try #require(try await fixture.orderKey(of: "$join")), term: .ownJoin(try await fixture.nid(try EventId("$join"))))))
        #expect(try await fixture.auditMatches(Self.room))
    }

    /// When the newest own join cannot be classified (no `prev_content`, and the event it replaced is not
    /// stored), the term is the newest own join transition placed in main, never a later profile change, and
    /// absent when no placed join is a transition (DC 11.3, round 2: R2-NOTIFICATIONS-01).
    @Test(arguments: UnclassifiedJoinCase.allCases)
    func unclassifiedNewestJoinFallsBackToTheNewestPlacedTransition(_ scenario: UnclassifiedJoinCase) async throws {
        // Arrange
        let fixture = try await UnreadFixture.make()
        try await fixture.join(Self.room)
        let history = scenario.history
        let rename = Self.ownMember("$rename", content: #"{"membership":"join","displayname":"Renamed"}"#, previous: nil, replaces: "$missing")
        try await fixture.applyState(
            try RoomEvents.join(
                RoomEvents.legacy([]), timeline: try history.members.map { try RoomEvents.decode($0.json, in: Self.room) }, in: Self.room))
        try await fixture.sync(Self.room, history.batch, edges: try UnreadEdges.first())
        let expected: ReadPositionResult =
            switch scenario.term {
            case .some(let term):
                .at(EffectiveReadPosition(key: try #require(try await fixture.orderKey(of: term)), term: .ownJoin(try await fixture.nid(try EventId(term)))))
            case .none:
                .beforeEverything
            }
        try await fixture.applyState(try RoomEvents.join(RoomEvents.legacy([]), timeline: [try RoomEvents.decode(rename.json, in: Self.room)], in: Self.room))

        // Act
        try await fixture.sync(Self.room, [.message("$u3"), rename.event, .message("$u4")], edges: try UnreadEdges.next(since: history.batch.count, limit: 20))
        let counts = try await fixture.mainCounts(Self.room)
        let position = try await fixture.position(Self.room, scope: .main)

        // Assert
        #expect(counts.unread == .exact(scenario.unread))
        #expect(position == expected)
    }

    /// An own member event as delivered in a timeline, with its JSON for the state ingest; `previous` is the
    /// `prev_content` membership JSON, absent when the server sent none.
    static func ownMember(_ id: String, content: String, previous: String?, replaces: String?) -> OwnMemberFixture {
        let members = [previous.map { #""prev_content":{"membership":\#($0)}"# }, replaces.map { #""replaces_state":"\#($0)""# }].compactMap(\.self)
        let unsigned = members.isEmpty ? nil : "{\(members.joined(separator: ","))}"
        let unsignedMember = unsigned.map { #","unsigned":\#($0)"# } ?? ""
        let json = #"{"event_id":"\#(id)","type":"m.room.member","state_key":"@me:example.org","sender":"@me:example.org","origin_server_ts":1700000000000,"content":\#(content)\#(unsignedMember)}"#
        let event = UnreadEvent(
            id: try! EventId(id), sender: UnreadFixture.me, type: "m.room.member", stateKey: "@me:example.org", content: content, unsigned: unsigned)
        return OwnMemberFixture(event: event, json: json)
    }
}

/// The histories placed before an unclassified own join, with the join term and main count each must give.
enum UnclassifiedJoinCase: CaseIterable, Sendable {
    /// A transition placed in main, then later messages: the transition is the term.
    case placedTransition
    /// A transition followed by a classified profile change: the transition is the term, not the profile change.
    case transitionThenProfileChange
    /// Only an own join that cannot be classified either: no term.
    case noClassifiedTransition
    /// A join without unsigned fields right after the own invite in the same run (a server that omits `prev_content`
    /// and `replaces_state`, the sweep's `spec-minimum`): the invite before it classifies it as the transition.
    case bareJoinAfterOwnInvite

    /// The first batch and the own member events in it.
    var history: UnclassifiedJoinHistory {
        let join = UnreadScopeTests.ownMember("$join", content: #"{"membership":"join"}"#, previous: #""invite""#, replaces: nil)
        let profile = UnreadScopeTests.ownMember("$profile", content: #"{"membership":"join","displayname":"New"}"#, previous: #""join""#, replaces: "$join")
        let unknown = UnreadScopeTests.ownMember("$unknown", content: #"{"membership":"join"}"#, previous: nil, replaces: "$gone")
        let invite = UnreadScopeTests.ownMember("$invite", content: #"{"membership":"invite"}"#, previous: nil, replaces: nil)
        let bare = UnreadScopeTests.ownMember("$bare", content: #"{"membership":"join"}"#, previous: nil, replaces: nil)
        switch self {
        case .placedTransition:
            return UnclassifiedJoinHistory(members: [join], batch: [.message("$u1"), join.event, .message("$u2")])
        case .transitionThenProfileChange:
            return UnclassifiedJoinHistory(members: [join, profile], batch: [.message("$u1"), join.event, .message("$u2"), profile.event])
        case .noClassifiedTransition:
            return UnclassifiedJoinHistory(members: [unknown], batch: [.message("$u1"), unknown.event, .message("$u2")])
        case .bareJoinAfterOwnInvite:
            return UnclassifiedJoinHistory(members: [invite, bare], batch: [.message("$u1"), invite.event, bare.event, .message("$u2")])
        }
    }

    /// The event ID of the expected join term, absent when none is expected.
    var term: String? {
        switch self {
        case .placedTransition, .transitionThenProfileChange: "$join"
        case .bareJoinAfterOwnInvite: "$bare"
        case .noClassifiedTransition: nil
        }
    }

    /// The expected main unread count: the messages after the term.
    var unread: Int {
        switch self {
        case .placedTransition, .transitionThenProfileChange, .bareJoinAfterOwnInvite: 3
        case .noClassifiedTransition: 4
        }
    }
}

/// A first batch with the own member events it holds.
struct UnclassifiedJoinHistory {
    /// The own member events, for the state ingest.
    let members: [OwnMemberFixture]
    /// The batch in timeline order.
    let batch: [UnreadEvent]
}

/// An own member event in both forms the tests need.
struct OwnMemberFixture {
    /// The event as a batch carries it.
    let event: UnreadEvent
    /// Its JSON text.
    let json: String
}
