import FabricCore
import FabricNotify
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Testing

/// A live message whose push decision waits for its room's push context (PN 1.7.6) in the conversation the person is
/// looking at (PN 1.7.9): it is being read, so it never notifies, whatever comes first after it. The order is forced:
/// each step is one ledger transaction the test commits with the attention facts of that moment, and the context grace
/// expires only when the test commits its deadline.
@Suite(.scratchDirectory)
struct FocusedContextHoldTests {
    /// The other member of the direct room.
    static let alice = try! UserId("@alice:example.org")
    /// A direct room whose joined member count is unknown, so `.m.rule.room_one_to_one` cannot be decided.
    static let room = try! RoomId("!dm:example.org")

    /// The person looking at `room`'s live edge, with input at `instant`.
    static func looking(at room: RoomId, input instant: ContinuousClock.Instant) -> AttentionFacts {
        .app(
            AppAttention(
                window: .keyAndVisible, session: .active, lastInput: .last(instant),
                timeline: .showing(VisibleTimeline(account: LedgerFixture.account, room: room, thread: .main, liveEdge: .visible, rows: []))))
    }

    /// The direct room with its member count unknown, and a clear message from alice placed live with `attention`.
    static func arrived(in fixture: LedgerFixture, attention: AttentionFacts) async throws {
        try await fixture.createRoom(Self.room, members: [Self.alice])
        try await fixture.unknownMemberCount(Self.room)
        try await fixture.sync(Self.room, [.text("$m", from: Self.alice, "hello")], origin: LedgerOrigins.live(), attention: attention)
    }

    /// Commits the store's pending deadlines in one `notify.deadlinesDue` transaction with `attention`.
    static func expireGraces(in fixture: LedgerFixture, attention: AttentionFacts) async throws {
        let deadlines = try await fixture.read { snapshot throws(StoreFailure) in try LedgerInspection.pendingDeadlines(in: snapshot) }
        try await fixture.write(.job(NotificationLedger.deadlinesJob, .random()), attention: attention) { txn throws(StoreFailure) in
            try fixture.ledger.deadlinesDue(deadlines, in: &txn)
        }
    }

    /// The message arrives while its conversation is shown at its live edge: it is settled as seen at once, with no wait
    /// for the room's context; the context arriving later, with the person elsewhere, posts nothing.
    @Test func aMessageArrivingInTheShownConversationNeverWaitsAndNeverNotifies() async throws {
        // Arrange
        let fixture = try await LedgerFixture.make()
        try await Self.arrived(in: fixture, attention: Self.looking(at: Self.room, input: fixture.instants.now))
        let atArrival = try await fixture.candidate(Self.room, try EventId("$m"))

        // Act
        try await fixture.partialMembers(Self.room, joined: 2)
        let after = try await fixture.candidate(Self.room, try EventId("$m"))
        let presented = try await fixture.presented()

        // Assert
        #expect(atArrival?.state == .suppressed(.focused))
        #expect(after?.state == .suppressed(.focused))
        #expect(presented.isEmpty)
        await fixture.release()
    }

    /// The message arrives with the person elsewhere and waits for its context; the person opens the conversation; the
    /// context grace then expires: the message is read, so it is settled as seen and posts nothing.
    @Test func aMessageWhoseConversationOpensWhileItWaitsPostsNothingAtTheGrace() async throws {
        // Arrange
        let fixture = try await LedgerFixture.make()
        try await Self.arrived(in: fixture, attention: .none)
        let waiting = try await fixture.candidate(Self.room, try EventId("$m"))

        // Act
        try await Self.expireGraces(in: fixture, attention: Self.looking(at: Self.room, input: fixture.instants.now))
        let after = try await fixture.candidate(Self.room, try EventId("$m"))
        let presented = try await fixture.presented()

        // Assert
        #expect(waiting?.state == .awaitingContext)
        #expect(after?.state == .suppressed(.focused))
        #expect(presented.isEmpty)
        await fixture.release()
    }

    /// The same order with the person elsewhere throughout: the grace posts the provisional decision, one notification,
    /// so the waits above are what made the difference.
    @Test func aMessageNobodyLooksAtIsPostedAtTheGrace() async throws {
        // Arrange
        let fixture = try await LedgerFixture.make()
        try await Self.arrived(in: fixture, attention: .none)

        // Act
        try await Self.expireGraces(in: fixture, attention: .none)
        let after = try await fixture.candidate(Self.room, try EventId("$m"))
        let presented = try await fixture.presented()

        // Assert
        #expect(after?.state == .shown(.individual))
        #expect(presented.count == 1)
        await fixture.release()
    }
}
