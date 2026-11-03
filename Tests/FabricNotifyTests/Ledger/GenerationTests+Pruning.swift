import FabricCore
import FabricNotify
import FabricStore
import FabricTestScratchTesting
import Testing

/// PN-T18's round-three extension: `notify.prune` with PN 1.7.1's retention (R3-NOTIFICATIONS-03). The windows are
/// the job's parameters, so the rule is proved at a small scale (windows of 20 decisions and 20 commits, chunks of 3
/// rows, so a drain takes several chunks); one test pins the production windows themselves.
extension GenerationTests {
    /// The room of the live bursts.
    static let chat = try! RoomId("!chat:example.org")
    /// The small windows the pruning tests run with.
    static let window: Int64 = 20

    /// Live messages in the chat room, each presented, then all read: every event takes two decisions (its present
    /// and its withdrawal) and ends with a terminal candidate and a terminal presented row.
    static func readBurst(_ fixture: LedgerFixture, prefix: String, count: Int) async throws {
        let events = (0..<count).map { TestEvent.text("$\(prefix)\($0)", from: alice, "live \($0)") }
        try await fixture.sync(chat, events, origin: LedgerOrigins.live(since: prefix))
        try await fixture.receipt(chat, at: try EventId("$\(prefix)\(count - 1)"))
    }

    /// The event integers of a burst, read in one snapshot.
    static func nids(_ fixture: LedgerFixture, prefix: String, count: Int) async throws -> Set<EventNid> {
        let view = try await fixture.inspect(chat, events: try (0..<count).map { try EventId("$\(prefix)\($0)") })
        return Set(view.nids.values)
    }

    /// The presented rows of the events in `events`.
    static func eventRows(_ rows: [PresentedNotification], of events: Set<EventNid>) -> [PresentedNotification] {
        rows.filter { row in
            guard case .event(_, let event)? = try? row.row.identifier.parts.subject else {
                return false
            }
            return events.contains(event)
        }
    }

    /// Whether a presented row is in a state `notify.prune` may delete.
    static func isTerminal(_ state: PresentedState) -> Bool {
        switch state {
        case .withdrawn, .dismissed, .rejected: true
        case .pending, .delivered: false
        }
    }

    /// The default prune keeps PN 1.7.1's windows: 10,000 decisions, 10,000 commits, chunks of 500 rows.
    @Test func defaultPruneKeepsTenThousandDecisionsAndCommitsInChunksOfFiveHundred() {
        // Arrange
        let job = NotifyPruneJob()

        // Act
        let windows = job.windows

        // Assert
        #expect(windows == PruneWindows(decisions: 10_000, commits: 10_000, chunkRows: 500))
    }

    /// After bursts of decisions and commits on both sides of windows of 20, a prune drained in chunks of 3 deletes
    /// exactly the terminal presented rows more than 20 decisions old and the terminal candidates placed more than
    /// 20 commits ago: the row at the window's first decision stays and the one before it goes; the rows inside both
    /// windows survive, and the summary and quarantine alert rows keep their generations, so the next summary and
    /// alert of the room take generation 2.
    ///
    /// The counts follow from the bursts: the catch-up's summary and the quarantine alert take decisions 1 to 4, and
    /// each read message two (its present, then its withdrawal), so the 48 decisions end at 49, and the window starts
    /// at 29, inside the 12-message burst's withdrawals (23 to 34). Pruned: the dismissed summary and alert, the 3 old
    /// rows and the burst's 6 withdrawn before 29 (11); kept terminal: the burst's other 6, 3 new and 4 later (13). The
    /// 15 candidates of the old and the long burst were placed more than 25 commits before the last; the summarised
    /// candidates stay open.
    @Test func prunedInChunksAfterBurstsKeepsExactlyTheRowsInsideBothWindows() async throws {
        // Arrange
        let fixture = try await LedgerFixture.make()
        fixture.homeserver.set(Self.start)
        try await fixture.createRooms([Self.room, Self.chat], members: [Self.alice, try UserId("@bob:example.org")])
        try await Self.catchUp(fixture, prefix: "a", count: 2, since: "night1")
        try await fixture.quarantine(Self.room)
        try await fixture.recordAllAdded()
        try await fixture.dismiss(try await fixture.presented().map(\.row.identifier))
        try await Self.readBurst(fixture, prefix: "old", count: 3)
        try await Self.readBurst(fixture, prefix: "f", count: 12)
        try await fixture.idleCommits(25)
        try await Self.readBurst(fixture, prefix: "new", count: 3)
        try await Self.readBurst(fixture, prefix: "g", count: 4)
        try await fixture.idleCommits(5)
        let clocks = try await fixture.clocks()
        let old = try await Self.nids(fixture, prefix: "old", count: 3)
        let recent = try await Self.nids(fixture, prefix: "new", count: 3)
        let presentedBefore = try await fixture.presented()
        let candidatesBefore = try await fixture.candidates(Self.chat) + fixture.candidates(Self.room)
        let edge = clocks.nextDecision - Self.window
        let inner = try #require(presentedBefore.first { $0.row.decisionSeq == edge && Self.isTerminal($0.row.state) })
        let outer = try #require(presentedBefore.first { $0.row.decisionSeq == edge - 1 && Self.isTerminal($0.row.state) })

        // Act
        try await fixture.prune(NotifyPruneJob(retainedDecisions: Self.window, retainedCommits: Self.window, chunkRows: 3))
        let presentedAfter = try await fixture.presented()
        let candidatesAfter = try await fixture.candidates(Self.chat) + fixture.candidates(Self.room)
        fixture.homeserver.set(Self.start.advanced(by: .seconds(2 * 60 * 60)))
        try await Self.catchUp(fixture, prefix: "b", count: 1, since: "night2")
        try await fixture.quarantine(Self.room)
        let rows = try await fixture.presented()

        // Assert
        let keptPresented = presentedBefore.filter { !Self.isTerminal($0.row.state) || $0.row.decisionSeq >= edge }
        let keptCandidates = candidatesBefore.filter { $0.state.isOpen || $0.arrivalCommit > clocks.commit - Self.window }
        let after = Set(presentedAfter.map(\.row.identifier.rawValue))
        #expect(clocks.nextDecision == 49)
        #expect(presentedBefore.count - keptPresented.count == 11)
        #expect(keptPresented.filter { Self.isTerminal($0.row.state) }.count == 13)
        #expect(after == Set(keptPresented.map(\.row.identifier.rawValue)))
        #expect(after.contains(inner.row.identifier.rawValue))
        #expect(!after.contains(outer.row.identifier.rawValue))
        #expect(Set(candidatesAfter.map(\.event)) == Set(keptCandidates.map(\.event)))
        #expect(candidatesBefore.count - keptCandidates.count == 15)
        #expect(Self.eventRows(presentedBefore, of: old).count == 3)
        #expect(Self.eventRows(presentedAfter, of: old).isEmpty)
        #expect(Self.eventRows(presentedAfter, of: recent).map(\.row.state) == [.withdrawn, .withdrawn, .withdrawn])
        #expect(candidatesAfter.filter { $0.event.map(old.contains) ?? false }.isEmpty)
        #expect(candidatesAfter.filter { $0.event.map(recent.contains) ?? false }.count == 3)
        #expect(Self.summaryRows(rows, generation: 1).isEmpty)
        #expect(Self.summaryRows(rows, generation: 2).map(\.row.state) == [.pending])
        #expect(Self.alertRows(rows, generation: 1).isEmpty)
        #expect(Self.alertRows(rows, generation: 2).map(\.row.state) == [.pending])
        await fixture.release()
    }

    /// One prune chunk deletes a terminal candidate placed exactly `window` commits before the last commit and keeps
    /// the one placed a commit later, and deletes a terminal presented row one decision older than the window and keeps
    /// the one at its first decision: both windows are exact at their edges.
    @Test func onePruneChunkDeletesTheRowsJustOutsideBothWindowsAndKeepsThoseJustInside() async throws {
        // Arrange
        let fixture = try await LedgerFixture.make()
        try await fixture.createRoom(Self.chat, members: [Self.alice, try UserId("@bob:example.org")])
        try await fixture.sync(Self.chat, [TestEvent.text("$p1", from: Self.alice, "first")], origin: LedgerOrigins.live(since: "p1"))
        try await fixture.sync(Self.chat, [TestEvent.text("$p2", from: Self.alice, "second")], origin: LedgerOrigins.live(since: "p2"))
        try await fixture.receipt(Self.chat, at: try EventId("$p2"))
        try await fixture.idleCommits(4)
        let clocks = try await fixture.clocks()
        let view = try await fixture.inspect(Self.chat, events: [try EventId("$p1"), try EventId("$p2")])
        let first = try #require(view.candidate(Self.chat, try EventId("$p1")))
        let second = try #require(view.candidate(Self.chat, try EventId("$p2")))
        let firstRow = try #require(view.presented(of: try EventId("$p1")).first)
        let secondRow = try #require(view.presented(of: try EventId("$p2")).first)
        let job = NotifyPruneJob(
            retainedDecisions: clocks.nextDecision - secondRow.row.decisionSeq, retainedCommits: clocks.commit - first.arrivalCommit, chunkRows: 10)

        // Act
        try await fixture.pruneOneChunk(job)
        let pruned = try await fixture.inspect(Self.chat, events: [try EventId("$p1"), try EventId("$p2")])

        // Assert
        #expect(second.arrivalCommit == first.arrivalCommit + 1)
        #expect(firstRow.row.decisionSeq == secondRow.row.decisionSeq - 1)
        #expect(Self.isTerminal(firstRow.row.state) && Self.isTerminal(secondRow.row.state))
        #expect(pruned.candidate(Self.chat, try EventId("$p1")) == nil)
        #expect(pruned.candidate(Self.chat, try EventId("$p2")) != nil)
        #expect(pruned.presented(of: try EventId("$p1")).isEmpty)
        #expect(pruned.presented(of: try EventId("$p2")).count == 1)
        await fixture.release()
    }
}
