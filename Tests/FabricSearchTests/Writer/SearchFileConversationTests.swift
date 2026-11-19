import FabricCore
import FabricJSON
import FabricSearch
import FabricStore
import FabricTestScratchTesting
import Foundation
import Testing

/// What leaving and forgetting a conversation, and a deletion after eviction, do to the search file (the lead's
/// decisions of 2026-11-17): leaving keeps a conversation's messages findable; forgetting removes every record of it at
/// once and for good, evicted messages included; a result never shows text the store knows was deleted, also for an
/// evicted message.
@Suite(.scratchDirectory)
struct SearchFileConversationTests {
    /// The conversation left or forgotten.
    static let room = TestIDs.room("going")
    /// Another conversation.
    static let other = TestIDs.room("staying")

    /// A conversation the person left keeps its messages findable. Fails if leaving is taken for forgetting.
    @Test func leftConversationStaysFindable() async throws {
        // Arrange
        let harness = try await SearchFileHarness.make()
        try await harness.receive([TestEvent.text("left-1", "roadmap draft", at: 1_700_000_000_000)], in: Self.room)

        // Act
        try await harness.store.setRoom(Self.room, own: .left)
        try await harness.drain()

        // Assert
        #expect(try await harness.events(withWord: "roadmap") == [TestIDs.event("left-1").rawValue])
        await harness.close()
    }

    /// A forgotten conversation's records go in the drain of the forgetting commit, the evicted ones too; another
    /// conversation's stay. Fails if the forget is not seen (no conversation row) or the drain removes only the
    /// messages the store still holds (the deliberate mistake: the conversation row skipped).
    @Test func forgottenConversationIsGoneInTheSameDrain() async throws {
        // Arrange
        let harness = try await SearchFileHarness.make()
        let old = TestEvent.text("forgot-old", "evicted secret", at: 1_600_000_000_000)
        let recent = TestEvent.text("forgot-new", "recent secret", at: 1_700_000_000_000)
        let kept = TestEvent.text("kept", "unrelated secret", at: 1_700_000_001_000)
        try await harness.receive([old, recent], in: Self.room)
        try await harness.receive([kept], in: Self.other)
        try await harness.evict(old, in: Self.room, releasingNumber: true)
        try await harness.drain()
        let beforeForget = try await harness.records().count

        // Act
        try await harness.forget(Self.room)
        let counts = try await harness.drain()

        // Assert
        #expect(beforeForget == 3)
        #expect(try await harness.records().map(\.event) == [kept.id.rawValue])
        #expect(try await harness.events(withWord: "secret") == [kept.id.rawValue])
        #expect(try await harness.events(withField: .conversation(Self.room)).isEmpty)
        #expect(counts.removed == 2)
        await harness.close()
    }

    /// A message evicted from the store and then deleted by its sender is gone from search after the next drain,
    /// whether or not eviction also dropped its interned number. Fails if a deletion of an event the store no longer
    /// holds is ignored (the deliberate mistake: no removal row without the event's row).
    @Test(arguments: [false, true])
    func evictedThenDeletedIsGone(releasingNumber: Bool) async throws {
        // Arrange
        let harness = try await SearchFileHarness.make()
        let old = TestEvent.text("evicted-then-deleted", "regretted words", at: 1_600_000_000_000)
        let newer = TestEvent.text("newer", "other words", at: 1_700_000_000_000)
        try await harness.receive([old, newer], in: Self.room)
        try await harness.evict(old, in: Self.room, releasingNumber: releasingNumber)
        try await harness.drain()
        let foundAfterEviction = try await harness.events(withWord: "regretted")
        let stillInterned = try await harness.interned(old)

        // Act
        try await harness.redactGone(old, in: Self.room)
        try await harness.drain()

        // Assert
        #expect(foundAfterEviction == [old.id.rawValue])
        #expect(stillInterned == !releasingNumber)
        #expect(try await harness.record(old) == nil)
        #expect(try await harness.events(withWord: "regretted").isEmpty)
        #expect(try await harness.events(withWord: "words") == [newer.id.rawValue])
        await harness.close()
    }

    /// A message evicted from the store, then redacted by its sender through the sync's real path: the sync stores the
    /// redaction event and, the target being gone, marks nothing at the target (`RedactionCascade.apply` answers
    /// `awaitingTarget`). The stored redaction itself removes the record in the next drain. Fails if only the target's
    /// marks are followed (the deliberate mistake: a redaction event's target ignored), which leaves the deleted text
    /// findable.
    @Test(arguments: [false, true])
    func evictedThenRedactedThroughTheSyncPathIsGone(releasingNumber: Bool) async throws {
        // Arrange
        let harness = try await SearchFileHarness.make()
        let old = TestEvent.text("evicted-then-redacted", "withdrawn statement", at: 1_600_000_000_000)
        let newer = TestEvent.text("newer-message", "ordinary statement", at: 1_700_000_000_000)
        try await harness.receive([old, newer], in: Self.room)
        try await harness.evict(old, in: Self.room, releasingNumber: releasingNumber)
        try await harness.drain()
        let foundAfterEviction = try await harness.events(withWord: "withdrawn")
        let redaction = TestEvent(
            id: TestIDs.event("redaction-of-evicted"), type: "m.room.redaction", sender: SearchStore.bob,
            timestamp: 1_700_000_100_000, content: ["redacts": .string(old.id.rawValue), "reason": "withdrawn"])

        // Act
        try await harness.store.store([redaction], in: Self.room)
        try await harness.drain()

        // Assert
        #expect(foundAfterEviction == [old.id.rawValue])
        #expect(try await harness.record(old) == nil)
        #expect(try await harness.events(withWord: "withdrawn").isEmpty)
        #expect(try await harness.events(withWord: "statement") == [newer.id.rawValue])
        #expect(try await harness.record(redaction) == nil)
        await harness.close()
    }
}
