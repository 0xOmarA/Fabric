import FabricCore
import FabricNotify
import FabricStore
import FabricTestScratchTesting
import Testing

/// PN-T18's round-three extension: `notify.prune` with PN 1.7.1's retention after 20,000 decisions and commits
/// (R3-NOTIFICATIONS-03).
extension GenerationTests {
    /// The room of the live bursts.
    static let chat = try! RoomId("!chat:example.org")

    /// Live messages in the chat room, each presented, then all read: every event takes two decisions (its present
    /// and its withdrawal) and ends with a terminal candidate and a terminal presented row.
    static func readBurst(_ fixture: LedgerFixture, prefix: String, count: Int) async throws {
        let events = (0..<count).map { TestEvent.text("$\(prefix)\($0)", from: alice, "live \($0)") }
        try await fixture.sync(chat, events, origin: LedgerOrigins.live(since: prefix))
        try await fixture.receipt(chat, at: try EventId("$\(prefix)\(count - 1)"))
    }

    /// The event integers of a burst.
    static func nids(_ fixture: LedgerFixture, prefix: String, count: Int) async throws -> Set<EventNid> {
        var found = Set<EventNid>()
        for index in 0..<count {
            if let nid = try await fixture.eventNid(try EventId("$\(prefix)\(index)")) {
                found.insert(nid)
            }
        }
        return found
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

    /// After 20,000 decisions and commits, the default prune deletes exactly the terminal presented rows more than
    /// 10,000 decisions old and the terminal candidates placed more than 10,000 commits ago; the rows inside both
    /// windows survive, and the summary and quarantine alert rows keep their generations.
    @Test func pruneAfterTwentyThousandDecisionsAndCommitsKeepsTheRetentionWindows() async throws {
        // Arrange
        let fixture = try await LedgerFixture.make()
        fixture.homeserver.set(Self.start)
        try await fixture.createRoom(Self.room, members: [Self.alice, try UserId("@bob:example.org")])
        try await fixture.createRoom(Self.chat, members: [Self.alice, try UserId("@bob:example.org")])
        try await Self.catchUp(fixture, prefix: "a", count: 2, since: "night1")
        try await fixture.quarantine(Self.room)
        try await fixture.recordAllAdded()
        try await fixture.dismiss(try await fixture.presented().map(\.row.identifier))
        try await Self.readBurst(fixture, prefix: "old", count: 3)
        try await Self.readBurst(fixture, prefix: "f", count: 6_000)
        try await fixture.idleCommits(10_500)
        try await Self.readBurst(fixture, prefix: "new", count: 3)
        try await Self.readBurst(fixture, prefix: "g", count: 4_000)
        try await fixture.idleCommits(9_600)
        let clocks = try await fixture.clocks()
        let old = try await Self.nids(fixture, prefix: "old", count: 3)
        let recent = try await Self.nids(fixture, prefix: "new", count: 3)
        let presentedBefore = try await fixture.presented()
        let candidatesBefore = try await fixture.candidates(Self.chat) + fixture.candidates(Self.room)

        // Act
        try await fixture.prune(NotifyPruneJob())
        let presentedAfter = try await fixture.presented()
        let candidatesAfter = try await fixture.candidates(Self.chat) + fixture.candidates(Self.room)
        fixture.homeserver.set(Self.start.advanced(by: .seconds(2 * 60 * 60)))
        try await Self.catchUp(fixture, prefix: "b", count: 1, since: "night2")
        try await fixture.quarantine(Self.room)
        let rows = try await fixture.presented()

        // Assert
        let keptPresented = presentedBefore.filter { !Self.isTerminal($0.row.state) || $0.row.decisionSeq >= clocks.nextDecision - 10_000 }
        let keptCandidates = candidatesBefore.filter { $0.state.isOpen || $0.arrivalCommit > clocks.commit - 10_000 }
        #expect(clocks.nextDecision > 20_000)
        #expect(clocks.commit > 20_000)
        #expect(presentedBefore.count - keptPresented.count == 4_011)
        #expect(keptPresented.filter { Self.isTerminal($0.row.state) }.count == 5_997)
        #expect(Set(presentedAfter.map(\.row.identifier.rawValue)) == Set(keptPresented.map(\.row.identifier.rawValue)))
        #expect(Set(candidatesAfter.map(\.event)) == Set(keptCandidates.map(\.event)))
        #expect(candidatesBefore.count - keptCandidates.count == 6_003)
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
}
