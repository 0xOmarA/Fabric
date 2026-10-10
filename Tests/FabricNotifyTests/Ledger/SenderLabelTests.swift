import FabricCore
import FabricNotify
import FabricStore
import FabricTestScratchTesting
import Testing

/// PN-T21: a live message whose sender's name is not known yet is presented at once with the full user ID, and the
/// lookup's state apply updates it silently with the display name (PN 1.7.10, R2-PERFORMANCE-02).
@Suite(.scratchDirectory)
struct SenderLabelTests {
    /// The sender whose name is looked up.
    static let alice = try! UserId("@alice:example.org")
    /// The room, with a lazy-loaded member list.
    static let room = try! RoomId("!big:example.org")

    /// A fixture whose room's member list is partial and whose lookup of Alice is pending.
    static func pendingFixture() async throws -> LedgerFixture {
        let fixture = try await LedgerFixture.make()
        try await fixture.createRoom(room, members: [])
        try await fixture.partialMembers(room, joined: 30)
        try await fixture.pendingLookup(room, of: alice)
        return fixture
    }

    /// Presented in its own transaction with the user ID (a mention, so the present sounds), added to the OS, then one
    /// silent `.passive` update with the display name.
    @Test func unknownSenderIsPresentedAtOnceAndUpdatedSilently() async throws {
        // Arrange
        let fixture = try await Self.pendingFixture()
        try await fixture.sync(Self.room, [.text("$m", from: Self.alice, "hi", mentions: [LedgerFixture.me])], origin: LedgerOrigins.live())
        let first = try await fixture.presented()
        try await fixture.recordAllAdded()

        // Act
        try await fixture.resolveLookup(Self.room, of: Self.alice, name: "Alice")
        let updated = try await fixture.presented()

        // Assert
        #expect(first.count == 1)
        guard case .message(_, let firstSender, _)? = first.first?.request?.text, case .message(_, let updatedSender, _)? = updated.first?.request?.text else {
            Issue.record("expected message texts")
            return
        }
        #expect(firstSender == .userId(Self.alice))
        #expect(first.first?.row.revision == 1)
        #expect(first.first?.request?.sound != NotificationSound.none)
        #expect(updatedSender == .name(UserText("Alice")))
        #expect(updated.first?.row.revision == 2)
        #expect(updated.first?.request?.sound == NotificationSound.none)
        #expect(updated.first?.request?.interruption == .passive)
        await fixture.release()
    }

    /// The name arrives before the reconciler gave the OS the present (the row still `pending`, no add recorded): the
    /// update carries the name and keeps the present's sound and interruption, since it is the first add the OS gets,
    /// so a mention whose sender's name commits before the reconciler's pass still sounds (PN 1.7.8).
    @Test func nameArrivingBeforeTheFirstAddKeepsThePresentsSound() async throws {
        // Arrange
        let fixture = try await Self.pendingFixture()
        try await fixture.sync(Self.room, [.text("$m", from: Self.alice, "hi", mentions: [LedgerFixture.me])], origin: LedgerOrigins.live())
        let first = try await fixture.presented()

        // Act
        try await fixture.resolveLookup(Self.room, of: Self.alice, name: "Alice")
        let updated = try await fixture.presented()

        // Assert
        guard case .message(_, let updatedSender, _)? = updated.first?.request?.text else {
            Issue.record("expected a message text")
            return
        }
        #expect(updatedSender == .name(UserText("Alice")))
        #expect(updated.first?.row.revision == 2)
        #expect(updated.first?.row.state == .pending)
        #expect(first.first?.request?.sound != NotificationSound.none)
        #expect(updated.first?.request?.sound == first.first?.request?.sound)
        #expect(updated.first?.request?.interruption == first.first?.request?.interruption)
        await fixture.release()
    }

    /// A notification the user dismissed before the name arrived is never updated or presented again.
    @Test func dismissedNotificationIsNotUpdatedByALateName() async throws {
        // Arrange
        let fixture = try await Self.pendingFixture()
        try await fixture.sync(Self.room, [.text("$m", from: Self.alice, "hi")], origin: LedgerOrigins.live())
        try await fixture.recordAllAdded()
        try await fixture.dismiss(try await fixture.presented().map(\.row.identifier))

        // Act
        try await fixture.resolveLookup(Self.room, of: Self.alice, name: "Alice")
        let after = try await fixture.presented()

        // Assert
        #expect(after.count == 1)
        #expect(after.first?.row.state == .dismissed)
        #expect(after.first?.row.revision == 1)
        await fixture.release()
    }

    /// With privacy `hidden` no sender appears, so the name changes nothing.
    @Test func hiddenPrivacyProducesNoUpdate() async throws {
        // Arrange
        let fixture = try await Self.pendingFixture()
        try await fixture.setPrivacy(.hidden)
        try await fixture.sync(Self.room, [.text("$m", from: Self.alice, "hi")], origin: LedgerOrigins.live())

        // Act
        try await fixture.resolveLookup(Self.room, of: Self.alice, name: "Alice")
        let after = try await fixture.presented()

        // Assert
        #expect(after.count == 1)
        #expect(after.first?.row.revision == 1)
        #expect(after.first?.request?.text == .activity(AccountLabel(user: LedgerFixture.me)))
        await fixture.release()
    }
}
