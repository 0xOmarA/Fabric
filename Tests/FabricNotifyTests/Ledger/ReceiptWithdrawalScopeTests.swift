import FabricCore
import FabricNotify
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Testing

/// The reach of a receipt's withdrawal (PN 1.7.8), at a small scale, in exact counts: a sync segment that marks every
/// room and moves the user's receipt over some messages of one room withdraws exactly the candidates of those
/// messages, and every other candidate, of that room and of the other marked rooms, stays shown (the clause of
/// `LedgerReductionBudgetTests` in scripts/coverage-suspended.txt).
@Suite(.scratchDirectory)
struct ReceiptWithdrawalScopeTests {
    /// The sender.
    static let alice = try! UserId("@alice:example.org")
    /// The rooms; the receipt moves in the first.
    static let rooms = (0..<3).map { try! RoomId("!scope\($0):example.org") }
    /// Messages per room.
    static let perRoom = 5
    /// The messages of the first room the receipt passes.
    static let covered = 3

    /// Fifteen shown messages in three rooms; one segment marks all three rooms' receipts and moves the first room's
    /// receipt to its third message: exactly those three candidates are withdrawn by the receipt, twelve stay shown.
    @Test func receiptOverMessagesOfOneRoomWithdrawsExactlyThoseCandidates() async throws {
        // Arrange
        let fixture = try await LedgerFixture.make()
        for room in Self.rooms {
            try await fixture.createRoom(room, members: [Self.alice])
        }
        for (index, room) in Self.rooms.enumerated() {
            try await fixture.sync(room, (0..<Self.perRoom).map { .text("$r\(index)m\($0)", from: Self.alice, "message \($0)") }, origin: LedgerOrigins.live())
        }
        let shownBefore = try await Self.states(fixture).filter { $0.value == .shown(.individual) }.count
        let receiptTarget = try EventId("$r0m\(Self.covered - 1)")
        let otherNewest = try Self.rooms.indices.dropFirst().map { try EventId("$r\($0)m\(Self.perRoom - 1)") }

        // Act
        try await fixture.write(LedgerOrigins.live()) { txn throws(StoreFailure) in
            try Self.moveReceipt(Self.rooms[0], to: receiptTarget, in: &txn)
            for (room, newest) in zip(Self.rooms.dropFirst(), otherNewest) {
                guard case .interned(let reference) = try txn.lookup(newest) else {
                    throw .constraint(ConstraintName(kind: .storeInvariant, detail: "the message was not placed"))
                }
                try txn.execute(TestEventWrite.touch, reference.nid, effect: .changes([.receipts: [.room(room)]]))
            }
        }
        let after = try await Self.states(fixture)

        // Assert
        let withdrawn = after.filter { $0.value == .withdrawn(.receipt) }.keys.sorted()
        #expect(shownBefore == Self.rooms.count * Self.perRoom)
        #expect(withdrawn == (0..<Self.covered).map { "$r0m\($0)" })
        #expect(after.filter { $0.value == .shown(.individual) }.count == Self.rooms.count * Self.perRoom - Self.covered)
        #expect(after.count == Self.rooms.count * Self.perRoom)
        await fixture.release()
    }

    /// Every candidate's state by its event ID.
    static func states(_ fixture: LedgerFixture) async throws -> [String: CandidateState] {
        var states: [String: CandidateState] = [:]
        for (index, room) in rooms.enumerated() {
            for message in 0..<perRoom {
                let id = "$r\(index)m\(message)"
                states[id] = try await fixture.candidate(room, try EventId(id))?.state
            }
        }
        return states
    }

    /// Writes the user's unthreaded `m.read` receipt of `room` at `event`, as a sync segment's receipt section does.
    static func moveReceipt(_ room: RoomId, to event: EventId, in txn: inout WriteTransaction) throws(StoreFailure) {
        let nid = try txn.intern(room)
        let user = try txn.intern(LedgerFixture.me)
        guard case .interned(let reference) = try txn.lookup(event), let key = try txn.query(TestItemKeyQuery.ofEvent, reference.nid).first else {
            throw .constraint(ConstraintName(kind: .storeInvariant, detail: "receipt at an unplaced event"))
        }
        try txn.execute(TestReceiptWrite.unthreaded, Parameters(nid, user, reference.nid, key), effect: .changes([.receipts: [.room(room)]]))
    }
}
