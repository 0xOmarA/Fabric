import FabricCore
import FabricNotify
import FabricStore
import FabricSync
import Foundation

/// Rooms of 10 live, individually shown candidates, and a segment that marks every room at once, as a response whose
/// device-list or receipt changes touch every room does (PN 1.7.4 step 5; backbone 9.1; BB-A22): each marked room's
/// open candidates are reduced in that one transaction.
enum ReductionWorkload {
    /// Live messages per room, each shown individually.
    static let eventsPerRoom = 10
    /// Rooms placed per segment while preparing.
    static let roomsPerSegment = 50
    /// The sender of every message.
    static let alice = try! UserId("@alice:example.org")
    /// The third member of every room.
    static let bob = try! UserId("@bob:example.org")

    /// Creates the rooms of the indices `rooms` and places their live messages; returns the rooms.
    static func prepare(_ fixture: LedgerFixture, rooms: Range<Int>) async throws -> [RoomId] {
        let roomIds = try rooms.map { index in try RoomId("!reduced\(index):example.org") }
        try await fixture.createRooms(roomIds, members: [alice, bob])
        for start in stride(from: 0, to: roomIds.count, by: roomsPerSegment) {
            let timelines = roomIds[start..<min(start + roomsPerSegment, roomIds.count)].map { room in
                RoomTimeline(room: room, events: (0..<eventsPerRoom).map { TestEvent.text(eventId(room, $0), from: alice, "message \($0)") }, limited: false)
            }
            try await fixture.syncMany(timelines, origin: LedgerOrigins.live())
        }
        return roomIds
    }

    /// One segment that marks every room's trust (a device-list change of a member every room shares) and moves the
    /// user's read receipt in the first room to its `covered`-th message; returns the SQLite steps and statement runs of
    /// its projections and the open-candidate rows the ledger's per-room steps read in it.
    static func markEveryRoom(_ roomIds: [RoomId], coveringInFirstRoom covered: Int, in fixture: LedgerFixture) async throws -> ReductionWork {
        let receiptAt = try EventId(eventId(roomIds[0], covered - 1))
        let readsBefore = fixture.ledger.memory.candidateRowsRead
        let work = try await fixture.write(LedgerOrigins.live(since: "s2")) { txn throws(StoreFailure) in
            for room in roomIds {
                let nid = try txn.intern(room)
                try txn.execute(TestMemberCountWrite.present, Parameters(nid, Int64(3)), effect: .changes([.trust: [.room(room)]]))
            }
            let first = try txn.intern(roomIds[0])
            let user = try txn.intern(LedgerFixture.me)
            guard case .interned(let reference) = try txn.lookup(receiptAt), let key = try txn.query(TestItemKeyQuery.ofEvent, reference.nid).first else {
                throw .constraint(ConstraintName(kind: .storeInvariant, detail: "receipt at an unplaced event"))
            }
            try txn.execute(TestReceiptWrite.unthreaded, Parameters(first, user, reference.nid, key), effect: .changes([.receipts: [.room(roomIds[0])]]))
            let statementsBefore = txn.connectionExecutedStatements
            try txn.runProjections(Set(ProjectionStage.allCases), restrictedTo: .everything)
            return ProjectionWork(steps: txn.projectionSteps, statements: txn.connectionExecutedStatements - statementsBefore)
        }
        return ReductionWork(
            projectionSteps: work.steps, projectionStatements: work.statements,
            candidateRowsRead: fixture.ledger.memory.candidateRowsRead - readsBefore)
    }

    /// How the candidates of every room stand.
    static func outcome(_ roomIds: [RoomId], in fixture: LedgerFixture) async throws -> ReductionOutcome {
        var shown = 0
        var withdrawnByReceipt = 0
        for room in roomIds {
            for candidate in try await fixture.candidates(room) {
                switch candidate.state {
                case .shown(.individual): shown += 1
                case .withdrawn(.receipt): withdrawnByReceipt += 1
                default: break
                }
            }
        }
        return ReductionOutcome(shown: shown, withdrawnByReceipt: withdrawnByReceipt)
    }

    /// The ID of message `index` of `room`.
    private static func eventId(_ room: RoomId, _ index: Int) -> String {
        "$\(room.rawValue.dropFirst())_\(index)"
    }
}

/// What the projection pass of the marking segment ran, read inside its transaction.
private struct ProjectionWork: Sendable {
    /// The SQLite steps of the projections' statements (`WriteTransaction.projectionSteps`).
    let steps: Int64
    /// The statement runs the writer connection started during the pass (`WriteTransaction.connectionExecutedStatements`).
    let statements: Int64
}

/// What the marking segment cost.
struct ReductionWork: Sendable, Equatable {
    /// The SQLite steps of its projections.
    let projectionSteps: Int64
    /// The statement runs of its projection pass: every room's reductions run a fixed set of statements for the
    /// room, so a statement per candidate (a second read of each candidate's stored event) adds one per candidate.
    let projectionStatements: Int64
    /// The open-candidate rows the ledger's per-room steps read (`LedgerMemory.candidateRowsRead`).
    let candidateRowsRead: Int64
}

/// How the workload's candidates stand after the marking segment.
struct ReductionOutcome: Sendable, Equatable {
    /// Candidates still shown individually.
    let shown: Int
    /// Candidates withdrawn because the user's receipt covers them.
    let withdrawnByReceipt: Int
}
