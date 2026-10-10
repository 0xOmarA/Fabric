import FabricCore
import FabricNotify
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Testing

/// PN 1.7.6 with CR-W7-12: a decryption grace that expires presents its placeholder with the envelope's sound only
/// for the owner that saw the event arrive; a new owner, which inherits the candidate without an arrival instant and
/// treats its grace as expired at once, presents the placeholder silently, as it would a late key (PN-S9).
@Suite(.scratchDirectory)
struct InheritedGraceTests {
    /// The other member of the direct room.
    static let alice = try! UserId("@alice:example.org")
    /// A direct encrypted room.
    static let room = try! RoomId("!dm:example.org")

    /// The grace expiries the store holds, as a new owner's `LedgerDeadlines` adopts them.
    static func pendingGraces(_ fixture: LedgerFixture) async throws -> [LedgerDeadline] {
        try await fixture.read { snapshot throws(StoreFailure) in try LedgerInspection.pendingDeadlines(in: snapshot) }
    }

    /// Commits `deadlines` in one `notify.deadlinesDue` job transaction.
    static func expire(_ deadlines: [LedgerDeadline], in fixture: LedgerFixture) async throws {
        try await fixture.write(.job(NotificationLedger.deadlinesJob, .random())) { txn throws(StoreFailure) in
            try fixture.ledger.deadlinesDue(deadlines, in: &txn)
        }
    }

    /// An undecryptable live DM placed by the previous owner: the new owner's first deadline transaction presents the
    /// placeholder, silently.
    @Test func newOwnerPresentsAnInheritedPlaceholderSilently() async throws {
        // Arrange
        let previous = try await LedgerFixture.make()
        try await previous.createRoom(Self.room, members: [Self.alice])
        try await previous.sync(Self.room, [.encrypted("$held", from: Self.alice)], origin: LedgerOrigins.live())
        let owner = try await previous.reopened()
        let inherited = try await Self.pendingGraces(owner)

        // Act
        try await Self.expire(inherited, in: owner)
        let candidate = try await owner.candidate(Self.room, try EventId("$held"))
        let presented = try await owner.presented()

        // Assert
        #expect(inherited.count == 1)
        #expect(candidate?.state == .placeholderShown)
        #expect(presented.count == 1)
        #expect(presented.first?.request?.category == .placeholder)
        #expect(presented.first?.request?.sound == NotificationSound.none)
        await owner.release()
    }

    /// The same DM placed by this owner: its grace expiry presents the placeholder with the envelope's sound
    /// (`.m.rule.encrypted_room_one_to_one`).
    @Test func ownerThatSawTheArrivalPresentsThePlaceholderWithItsSound() async throws {
        // Arrange
        let owner = try await LedgerFixture.make()
        try await owner.createRoom(Self.room, members: [Self.alice])
        try await owner.sync(Self.room, [.encrypted("$held", from: Self.alice)], origin: LedgerOrigins.live())
        let graces = try await Self.pendingGraces(owner)

        // Act
        try await Self.expire(graces, in: owner)
        let candidate = try await owner.candidate(Self.room, try EventId("$held"))
        let presented = try await owner.presented()

        // Assert
        #expect(graces.count == 1)
        #expect(candidate?.state == .placeholderShown)
        #expect(presented.count == 1)
        #expect(presented.first?.request?.category == .placeholder)
        #expect(presented.first?.request?.sound == .standard)
        await owner.release()
    }
}
