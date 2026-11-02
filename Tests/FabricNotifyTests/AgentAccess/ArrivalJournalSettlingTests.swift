import FabricCore
import FabricE2EE
import FabricNotify
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Testing

/// AA-T24 (agent access 8.2 "Settling", 18): over random arrivals with pending highlights and pending decryptions, a
/// reader that reads up to the settled watermark after every step never reads a row whose highlight is undecided, reads
/// every row exactly once in sequence order, and meets at most one settle row per event, so a waiter for a mention or a
/// message gets it once, when it is known.
@Suite(.scratchDirectory)
struct ArrivalJournalSettlingTests {
    /// The room.
    static let room = try! RoomId("!settling:example.org")

    /// Seeds 1 to 10: 60 random steps each of placements (a third with an undecided highlight, a third waiting for a
    /// key), late highlight decisions, late decryptions (whose own highlight may be undecided again) and reads, then every
    /// decision and a final read.
    @Test(arguments: Array(UInt64(1)...UInt64(10)))
    func journalSettlesBeforeCursorsPass(seed: UInt64) async throws {
        // Arrange
        var generator = SeededGenerator(seed: seed)
        let journal = ArrivalJournal(recording: ArrivalRecording(.recording), clock: ObservedHomeserverClock(continuous: ContinuousClock()))
        let fixture = try await LedgerFixture.make()
        var reader = SettlingReader()
        var placed: [EventNid] = []

        // Act
        for step in 0..<60 {
            switch Int.random(in: 0..<10, using: &generator) {
            case 0...3:
                let mention: ArrivalMention = Int.random(in: 0..<3, using: &generator) == 0 ? .pending : .decided(Bool.random(using: &generator))
                let waitsForKey = Int.random(in: 0..<3, using: &generator) == 0
                placed.append(try await Self.place("$e\(step)", mention: mention, waitsForKey: waitsForKey, journal: journal, in: fixture))
            case 4...5 where !placed.isEmpty:
                let event = placed[Int.random(in: 0..<placed.count, using: &generator)]
                let mentions = Bool.random(using: &generator)
                try await fixture.write(.commandImport(.random())) { txn throws(StoreFailure) in try journal.settleMention(of: event, mentionsMe: mentions, in: &txn) }
            case 6...7 where !placed.isEmpty:
                let event = placed[Int.random(in: 0..<placed.count, using: &generator)]
                let mention: ArrivalMention = Int.random(in: 0..<4, using: &generator) == 0 ? .pending : .decided(Bool.random(using: &generator))
                try await fixture.write(.commandImport(.random())) { txn throws(StoreFailure) in try journal.recordSettle(of: event, mention: mention, in: &txn) }
            default:
                try await reader.read(fixture)
            }
        }
        for event in placed {
            try await fixture.write(.commandImport(.random())) { txn throws(StoreFailure) in try journal.settleMention(of: event, mentionsMe: false, in: &txn) }
        }
        try await reader.read(fixture)
        let all = try await fixture.read { snapshot throws(StoreFailure) in try ArrivalJournalRead.rows(after: 0, upTo: Int64.max, limit: 10_000, in: snapshot) }

        // Assert
        #expect(reader.undecidedReads == 0)
        #expect(reader.delivered == all.map(\.seq))
        let settles = all.filter { $0.source == .settle }.compactMap(\.event)
        #expect(Set(settles).count == settles.count)
        #expect(all.filter { $0.source == .settle }.allSatisfy { settle in all.contains { $0.seq == settle.settles && $0.flags.contains(.decryptionPending) } })
    }

    /// Records the placement of a new event of the room.
    static func place(_ id: String, mention: ArrivalMention, waitsForKey: Bool, journal: ArrivalJournal, in fixture: LedgerFixture) async throws -> EventNid {
        try await fixture.write(.commandImport(.random())) { txn throws(StoreFailure) -> EventNid in
            let room = try txn.intern(Self.room)
            let event = try txn.intern(try! EventId(id), receivedIn: room).nid
            try journal.recordPlaced(
                ArrivalPlacement(
                    room: room, event: event, type: "m.room.message", sender: try txn.intern(try! UserId("@alice:example.org")), stateKey: nil, ownMembership: false,
                    flags: waitsForKey ? ArrivalFlags([.decryptionPending]) : ArrivalFlags(), mention: mention, serverTimestamp: nil),
                in: &txn)
            return event
        }
    }
}

/// A reader that reads the journal up to the settled watermark from its cursor.
struct SettlingReader {
    /// The sequences read, in order.
    private(set) var delivered: [Int64] = []
    /// Rows read while their highlight was undecided.
    private(set) var undecidedReads = 0

    /// Reads every row after the cursor up to the watermark and moves the cursor past them.
    mutating func read(_ fixture: LedgerFixture) async throws {
        let cursor = delivered.last ?? 0
        let rows = try await fixture.read { snapshot throws(StoreFailure) in
            try ArrivalJournalRead.rows(after: cursor, upTo: try ArrivalJournalRead.settledWatermark(in: snapshot), limit: 10_000, in: snapshot)
        }
        undecidedReads += rows.filter { $0.flags.contains(.highlightPending) }.count
        delivered += rows.map(\.seq)
    }
}
