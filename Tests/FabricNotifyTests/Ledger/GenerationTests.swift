import FabricCore
import FabricNotify
import FabricStore
import FabricTestScratchTesting
import Testing

/// PN-T18: recurring subjects start a new generation after a dismissal (PN 1.7.1, 1.7.3, 1.7.5, 1.8.3;
/// R2-NOTIFICATIONS-05, R2-INTEGRITY-06, R3-NOTIFICATIONS-03, R3-NOTIFICATIONS-08).
@Suite(.scratchDirectory)
struct GenerationTests {
    /// The sender.
    static let alice = try! UserId("@alice:example.org")
    /// The room.
    static let room = try! RoomId("!busy:example.org")
    /// Two days in milliseconds: old enough to be summarised only.
    static let twoDays: Int64 = 2 * 24 * 60 * 60 * 1_000
    /// The homeserver's time of the first quarantine.
    static let start = ServerInstant(milliseconds: 1_700_000_000_000)

    /// Old messages of a catch-up response from `since`, each summarised.
    static func catchUp(_ fixture: LedgerFixture, prefix: String, count: Int, since: String) async throws {
        let events = (0..<count).map { TestEvent.text("$\(prefix)\($0)", from: alice, "old \($0)", age: twoDays) }
        try await fixture.sync(room, events, origin: LedgerOrigins.catchUp(since: since))
    }

    /// The presented rows of summary generation `generation`.
    static func summaryRows(_ rows: [PresentedNotification], generation: Int64) -> [PresentedNotification] {
        rows.filter { row in
            guard case .summary(_, let found)? = try? row.row.identifier.parts.subject else {
                return false
            }
            return found == generation
        }
    }

    /// The presented rows of quarantine-alert generation `generation`.
    static func alertRows(_ rows: [PresentedNotification], generation: Int64) -> [PresentedNotification] {
        rows.filter { row in
            guard case .alert(.quarantinedActivity, _, let found)? = try? row.row.identifier.parts.subject else {
                return false
            }
            return found == generation
        }
    }

    /// A summary dismissed in the OS is never updated; the next summarised candidate starts generation + 1 with its
    /// own count; a shown summary is updated in place, never presented again; a withdrawn one (every candidate read)
    /// starts a new generation too.
    @Test func recurringSummariesStartANewGenerationAfterDismissalOrWithdrawal() async throws {
        // Arrange
        let fixture = try await LedgerFixture.make()
        try await fixture.createRoom(Self.room, members: [Self.alice, try UserId("@bob:example.org")])
        try await Self.catchUp(fixture, prefix: "a", count: 3, since: "night1")
        try await fixture.recordAllAdded()
        let first = try await fixture.summary(Self.room)
        try await fixture.dismiss(Self.summaryRows(try await fixture.presented(), generation: 1).map(\.row.identifier))

        // Act
        try await Self.catchUp(fixture, prefix: "b", count: 2, since: "night2")
        let second = try await fixture.summary(Self.room)
        try await fixture.recordAllAdded()
        try await Self.catchUp(fixture, prefix: "c", count: 2, since: "night3")
        let updated = try await fixture.summary(Self.room)
        let rowsBeforeRead = try await fixture.presented()
        try await fixture.receipt(Self.room, at: try EventId("$c1"))
        let withdrawn = try await fixture.summary(Self.room)
        try await Self.catchUp(fixture, prefix: "d", count: 1, since: "night4")
        let third = try await fixture.summary(Self.room)
        let rows = try await fixture.presented()

        // Assert
        #expect(first?.generation == 1)
        #expect(first?.counted == 3)
        #expect(second?.generation == 2)
        #expect(second?.counted == 2)
        #expect(updated?.generation == 2)
        #expect(updated?.counted == 4)
        #expect(Self.summaryRows(rowsBeforeRead, generation: 2).map(\.row.revision) == [2])
        #expect(withdrawn?.state == .withdrawn)
        #expect(third?.generation == 3)
        #expect(third?.counted == 1)
        #expect(Self.summaryRows(rows, generation: 1).map(\.row.state) == [.dismissed])
        #expect(Self.summaryRows(rows, generation: 2).map(\.row.state) == [.withdrawn])
        #expect(Self.summaryRows(rows, generation: 3).map(\.row.state) == [.pending])
        await fixture.release()
    }

    /// The quarantine alert: dismissed, a new quarantine within the hour presents nothing, one after the hour on the
    /// homeserver clock presents generation + 1; withdrawn by a verified repair, the next quarantine presents at
    /// once.
    @Test func quarantineAlertGenerationsFollowTheHourlyRule() async throws {
        // Arrange
        let fixture = try await LedgerFixture.make()
        fixture.homeserver.set(Self.start)
        try await fixture.createRoom(Self.room, members: [Self.alice])
        try await fixture.quarantine(Self.room)
        try await fixture.recordAllAdded()
        try await fixture.dismiss(Self.alertRows(try await fixture.presented(), generation: 1).map(\.row.identifier))

        // Act
        fixture.homeserver.set(Self.start.advanced(by: .seconds(10 * 60)))
        try await fixture.quarantine(Self.room)
        let withinHour = Self.alertRows(try await fixture.presented(), generation: 2)
        fixture.homeserver.set(Self.start.advanced(by: .seconds(61 * 60)))
        try await fixture.quarantine(Self.room)
        let afterHour = Self.alertRows(try await fixture.presented(), generation: 2)
        try await fixture.repair(Self.room)
        let afterRepair = try await fixture.quarantineAlert(Self.room)
        try await fixture.quarantine(Self.room)
        let alert = try await fixture.quarantineAlert(Self.room)

        // Assert
        #expect(withinHour.isEmpty)
        #expect(afterHour.map(\.row.state) == [.pending])
        #expect(afterRepair?.state == .withdrawn)
        #expect(alert?.generation == 3)
        #expect(alert?.state == .shown)
        await fixture.release()
    }

    /// After `notify.prune` removed every terminal presented row of the room, the next summary and quarantine alert
    /// still take an unused generation and are presented: their counters live in rows that are never pruned.
    @Test func generationsAreNeverReusedAfterPruning() async throws {
        // Arrange
        let fixture = try await LedgerFixture.make()
        fixture.homeserver.set(Self.start)
        try await fixture.createRoom(Self.room, members: [Self.alice, try UserId("@bob:example.org")])
        try await Self.catchUp(fixture, prefix: "a", count: 2, since: "night1")
        try await fixture.quarantine(Self.room)
        try await fixture.recordAllAdded()
        try await fixture.dismiss(try await fixture.presented().map(\.row.identifier))
        let beforePrune = try await fixture.presented().count

        // Act
        try await fixture.prune(retainedDecisions: 0, retainedCommits: 0)
        let afterPrune = try await fixture.presented().count
        fixture.homeserver.set(Self.start.advanced(by: .seconds(2 * 60 * 60)))
        try await Self.catchUp(fixture, prefix: "b", count: 1, since: "night2")
        try await fixture.quarantine(Self.room)
        let rows = try await fixture.presented()

        // Assert
        #expect(beforePrune == 2)
        #expect(afterPrune == 0)
        #expect(Self.summaryRows(rows, generation: 2).map(\.row.state) == [.pending])
        #expect(Self.alertRows(rows, generation: 2).map(\.row.state) == [.pending])
        #expect(rows.count == 2)
        await fixture.release()
    }

    /// A summary dismissed in the OS while candidates joined it before the reconciler learned the dismissal: the
    /// recorded dismissal moves exactly the candidates decided after the OS was last given the summary to generation
    /// + 1, which is presented.
    @Test func dismissalLearnedLateMovesTheNewerCandidatesToTheNextGeneration() async throws {
        // Arrange
        let fixture = try await LedgerFixture.make()
        try await fixture.createRoom(Self.room, members: [Self.alice, try UserId("@bob:example.org")])
        try await Self.catchUp(fixture, prefix: "a", count: 3, since: "night1")
        try await fixture.recordAllAdded()
        let identifier = try #require(Self.summaryRows(try await fixture.presented(), generation: 1).first?.row.identifier)
        try await Self.catchUp(fixture, prefix: "b", count: 2, since: "night2")

        // Act
        try await fixture.dismiss([identifier])
        let summary = try await fixture.summary(Self.room)
        let candidates = try await fixture.candidates(Self.room)
        let rows = try await fixture.presented()

        // Assert
        #expect(summary?.generation == 2)
        #expect(summary?.counted == 2)
        #expect(candidates.filter { $0.summaryGeneration == 1 }.count == 3)
        #expect(candidates.filter { $0.summaryGeneration == 2 }.count == 2)
        #expect(Self.summaryRows(rows, generation: 1).map(\.row.state) == [.dismissed])
        #expect(Self.summaryRows(rows, generation: 2).map(\.row.state) == [.pending])
        await fixture.release()
    }
}
