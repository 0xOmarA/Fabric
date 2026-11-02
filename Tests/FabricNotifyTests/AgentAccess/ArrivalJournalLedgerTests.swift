import FabricCore
import FabricE2EE
import FabricJSON
import FabricNotify
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Foundation
import Testing

/// Agent access's arrival journal as the notification ledger writes it (agent access 8.2, CR-W12-53 (1), (5)): the
/// ledger's own eligibility decides, never the writer, so an event arrives once, at its first placement at or above its
/// room's horizon; gaps after the horizon, late decryptions and late highlight decisions are recorded on the same
/// sequence; and nothing is written for an account without a grant.
@Suite(.scratchDirectory)
struct ArrivalJournalLedgerTests {
    /// The other member.
    static let alice = try! UserId("@alice:example.org")
    /// Another member.
    static let bob = try! UserId("@bob:example.org")
    /// The room.
    static let room = try! RoomId("!journal:example.org")

    /// After an initial login's skeleton (whose horizon is above everything it placed), a live limited batch of a
    /// message, the user's own message, a reaction and a member event; a notification gap fill closing the gap that batch
    /// left; a visible-gap page into the history before the horizon; and a batch committed by a repair (an intent): the
    /// journal holds the live batch's and the fill's events once each, every type and both senders, and one gap row, and
    /// nothing of the skeleton, the old history or the repair.
    @Test func arrivalJournalRecordsFirstPlacementsAfterTheHorizonOnly() async throws {
        // Arrange
        let fixture = try await LedgerFixture.make(arrivals: Self.journal(.recording))
        try await fixture.createRoom(Self.room, members: [Self.alice], origin: LedgerOrigins.initialSkeleton(.partial(index: 0)))
        try await fixture.sync(Self.room, [.text("$old", from: Self.alice, "old")], limited: true, origin: LedgerOrigins.initialSkeleton())
        let before = try #require(try await fixture.gaps(Self.room).first)
        let live: [TestEvent] = [
            .text("$hello", from: Self.alice, "hello"), .text("$mine", from: LedgerFixture.me, "mine"),
            .event("$like", from: Self.alice, type: "m.reaction", content: ["m.relates_to": ["rel_type": "m.annotation", "event_id": "$hello", "key": "+1"]]),
            .member("$bob-join", user: Self.bob, "join"),
        ]

        // Act
        try await fixture.sync(Self.room, live, limited: true, origin: LedgerOrigins.live(since: "s2"))
        let after = try await fixture.gaps(Self.room).filter { $0 != before }
        for gap in after {
            try await fixture.page(Self.room, gap: gap, [.text("$filled", from: Self.alice, "filled")], closing: true, origin: LedgerOrigins.gapFill)
        }
        try await fixture.page(Self.room, gap: before, [.text("$older", from: Self.alice, "older")], closing: false, origin: LedgerOrigins.visibleGap(Self.room))
        try await fixture.sync(Self.room, [.text("$repaired", from: Self.alice, "repaired")], origin: .intent(IntentID.random(), .random()))
        let rows = try await Self.rows(fixture)

        // Assert
        #expect(after.count == 1)
        #expect(rows.filter { $0.source == .roomEvent }.map(\.event) == ["$hello", "$mine", "$like", "$bob-join", "$filled"].map { try? EventId($0) })
        #expect(rows.filter { $0.source == .roomEvent }.map(\.type) == ["m.room.message", "m.room.message", "m.reaction", "m.room.member", "m.room.message"])
        #expect(rows.first { $0.event == (try? EventId("$mine")) }?.flags.contains(.fromMe) == true)
        #expect(rows.first { $0.event == (try? EventId("$hello")) }?.flags.contains(.fromMe) == false)
        #expect(rows.first { $0.event == (try? EventId("$bob-join")) }?.stateKey == Self.bob.rawValue)
        #expect(rows.filter { $0.source == .gap }.map(\.room) == [Self.room])
        #expect(rows.count == 6)
    }

    /// With no grant nothing is written; the first commit after the account's first grant starts an epoch; the first
    /// commit after its last grant went deletes every row and the epoch; a grant again starts a new epoch.
    @Test func arrivalJournalIsWrittenOnlyForAccountsWithAGrant() async throws {
        // Arrange
        let journal = Self.journal(.off)
        let fixture = try await LedgerFixture.make(arrivals: journal)
        try await fixture.createRoom(Self.room, members: [Self.alice], origin: LedgerOrigins.initialSkeleton())
        var states: [JournalSnapshot] = []

        // Act
        for (index, recording) in [ArrivalRecordingState.off, .recording, .off, .recording].enumerated() {
            journal.recording.set(recording)
            try await fixture.sync(Self.room, [.text("$m\(index)", from: Self.alice, "m\(index)")], origin: LedgerOrigins.live(since: "t\(index)"))
            states.append(try await Self.snapshot(fixture))
        }

        // Assert
        #expect(states.map(\.events) == [[], [try EventId("$m1")], [], [try EventId("$m3")]])
        #expect(states.map { $0.epoch == nil } == [true, false, true, false])
        #expect(states[1].epoch != states[3].epoch)
    }

    /// A limited batch in a room whose push rules mute it leaves a gap after the horizon that PN would not fill: with a
    /// grant the journal records the gap and makes its own gap work (PN's work row, from which the job path creates the
    /// gap fill); without one there is neither.
    @Test(arguments: [ArrivalRecordingState.recording, .off])
    func mutedRoomGapGetsTheJournalsOwnGapWork(_ recording: ArrivalRecordingState) async throws {
        // Arrange
        let fixture = try await LedgerFixture.make(arrivals: Self.journal(recording))
        try await fixture.createRoom(Self.room, members: [Self.alice], origin: LedgerOrigins.initialSkeleton())
        let mute: JSONValue = [
            "global": [
                "override": [
                    [
                        "rule_id": .string(Self.room.rawValue), "default": false, "enabled": true,
                        "conditions": [["kind": "event_match", "key": "room_id", "pattern": .string(Self.room.rawValue)]], "actions": [],
                    ]
                ]
            ]
        ]
        try await fixture.write(.commandImport(.random())) { txn throws(StoreFailure) in
            try txn.execute(TestRulesWrite.global, mute.encoded(), effect: .changes([.pushRules: [.account]]))
        }

        // Act
        try await fixture.sync(Self.room, [.text("$after", from: Self.alice, "after")], limited: true, origin: LedgerOrigins.live(since: "s2"))
        let rows = try await Self.rows(fixture)
        let work = try await fixture.read { snapshot throws(StoreFailure) in try snapshot.query(JournalGapWorkCount.all, NoBindings()).first ?? 0 }

        // Assert
        switch recording {
        case .recording:
            #expect(rows.filter { $0.source == .gap }.count == 1)
            #expect(work == 1)
        case .off:
            #expect(rows.isEmpty)
            #expect(work == 0)
        }
    }

    /// An encrypted message arrives with `decryption_pending`; the transaction that persists its plaintext appends one
    /// settle row pointing at it, with the decrypted message's mention known; a second decryption mark adds none.
    @Test func lateDecryptionAppendsOneSettleRow() async throws {
        // Arrange
        let fixture = try await LedgerFixture.make(arrivals: Self.journal(.recording))
        try await fixture.createRoom(Self.room, members: [Self.alice, Self.bob], origin: LedgerOrigins.initialSkeleton())
        try await fixture.sync(Self.room, [.encrypted("$secret", from: Self.alice)], origin: LedgerOrigins.live(since: "s2"))
        let pending = try await Self.rows(fixture)
        let content: JSONValue = ["msgtype": "m.text", "body": "hi", "m.mentions": ["user_ids": [.string(LedgerFixture.me.rawValue)]]]

        // Act
        try await fixture.decrypt(Self.room, try EventId("$secret"), type: "m.room.message", content: content)
        try await fixture.decrypt(Self.room, try EventId("$secret"), type: "m.room.message", content: content)
        let rows = try await Self.rows(fixture)

        // Assert
        #expect(pending.map { $0.flags.contains(.decryptionPending) } == [true])
        #expect(rows.count == 2)
        #expect(rows.last?.source == .settle)
        #expect(rows.last?.settles == pending.first?.seq)
        #expect(rows.last?.event == (try EventId("$secret")))
        #expect(rows.last?.flags.contains(.decryptionPending) == false)
        #expect(rows.last?.flags.contains(.mentionsMe) == true)
    }

    /// A message whose highlight the ledger cannot decide yet (the room's joined member count is unknown) holds the
    /// settled watermark just before its row while a later row (undecided too) is written; when the ledger's context
    /// graces end it decides, the rows' flags clear in place and the watermark reaches the newest row.
    @Test func undecidedHighlightHoldsTheWatermark() async throws {
        // Arrange
        let fixture = try await LedgerFixture.make(arrivals: Self.journal(.recording))
        try await fixture.createRoom(Self.room, members: [Self.alice], origin: LedgerOrigins.initialSkeleton())
        try await fixture.sync(Self.room, [.text("$first", from: Self.alice, "first")], origin: LedgerOrigins.live(since: "s2"))
        try await fixture.unknownMemberCount(Self.room)
        try await fixture.sync(Self.room, [.text("$undecided", from: Self.alice, "hello")], origin: LedgerOrigins.live(since: "s3"))
        try await fixture.sync(Self.room, [.text("$later", from: Self.alice, "later")], origin: LedgerOrigins.live(since: "s4"))
        let held = try await Self.watermark(fixture)
        let graces = try await fixture.read { snapshot throws(StoreFailure) in try LedgerInspection.pendingDeadlines(in: snapshot) }

        // Act
        try await fixture.write(.job(NotificationLedger.deadlinesJob, .random())) { txn throws(StoreFailure) in
            try fixture.ledger.deadlinesDue(graces, in: &txn)
        }
        let released = try await Self.watermark(fixture)
        let rows = try await Self.rows(fixture)

        // Assert
        #expect(rows.map(\.event) == ["$first", "$undecided", "$later"].map { try? EventId($0) })
        #expect(held == rows[0].seq)
        #expect(released == rows[2].seq)
        #expect(rows.allSatisfy { !$0.flags.contains(.highlightPending) })
    }

    /// A journal whose switch starts at `state`, its rows dated by a clock that has observed nothing.
    static func journal(_ state: ArrivalRecordingState) -> ArrivalJournal {
        ArrivalJournal(recording: ArrivalRecording(state), clock: ObservedHomeserverClock(continuous: ContinuousClock()))
    }

    /// Every row of `fixture`'s journal, oldest first.
    static func rows(_ fixture: LedgerFixture) async throws -> [ArrivalRecord] {
        try await fixture.read { snapshot throws(StoreFailure) in try ArrivalJournalRead.rows(after: 0, upTo: Int64.max, limit: 1_000, in: snapshot) }
    }

    /// The settled watermark of `fixture`'s journal.
    static func watermark(_ fixture: LedgerFixture) async throws -> Int64 {
        try await fixture.read { snapshot throws(StoreFailure) in try ArrivalJournalRead.settledWatermark(in: snapshot) }
    }

    /// The journal's epoch and the events of its rows.
    static func snapshot(_ fixture: LedgerFixture) async throws -> JournalSnapshot {
        try await fixture.read { snapshot throws(StoreFailure) in
            let epoch: ArrivalEpoch? =
                switch try ArrivalJournalRead.epoch(in: snapshot) {
                case .open(let epoch, _): epoch
                case .notWritten: nil
                }
            return JournalSnapshot(epoch: epoch, events: try ArrivalJournalRead.rows(after: 0, upTo: Int64.max, limit: 1_000, in: snapshot).compactMap(\.event))
        }
    }
}

/// The journal's epoch and the events of its rows at one moment.
struct JournalSnapshot: Sendable, Equatable {
    /// The epoch, absent while nothing is written.
    let epoch: ArrivalEpoch?
    /// The events of its rows.
    let events: [EventId]
}

/// PN's gap work rows.
enum JournalGapWorkCount: StoreQuery {
    /// Every row.
    case all

    /// No parameters.
    typealias Bindings = NoBindings
    /// The count.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString { "SELECT COUNT(*) FROM notify_gap_work" }
    /// `notify`.
    var module: SchemaModuleID { NotifyModule.id }
}
