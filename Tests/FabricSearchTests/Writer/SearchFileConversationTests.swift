import FabricSearch
import FabricCore
import FabricJSON
import FabricStore
import FabricTestScratchTesting
import Foundation
import Testing

@Suite(.scratchDirectory)
struct SearchFileConversationTests {
    /// The conversation left or forgotten.
    static let room = TestIDs.room("going")
    /// Another conversation.
    static let other = TestIDs.room("staying")

    /// A conversation the person left keeps its messages findable. Fails if leaving is taken for forgetting.
    @Test func leftConversationStaysFindable() async throws {
        let harness = try await SearchFileHarness.make()
        try await harness.receive([TestEvent.text("left-1", "roadmap draft", at: 1_700_000_000_000)], in: Self.room)

        try await harness.store.setRoom(Self.room, own: .left)
        try await harness.drain()

        #expect(try await harness.events(withWord: "roadmap") == [TestIDs.event("left-1").rawValue])
        await harness.close()
    }

    @Test func forgottenConversationIsGoneInTheSameDrain() async throws {
        let harness = try await SearchFileHarness.make()
        let old = TestEvent.text("forgot-old", "older secret", at: 1_600_000_000_000)
        let recent = TestEvent.text("forgot-new", "recent secret", at: 1_700_000_000_000)
        let kept = TestEvent.text("kept", "unrelated secret", at: 1_700_000_001_000)
        try await harness.receive([old, recent], in: Self.room)
        try await harness.receive([kept], in: Self.other)
        let beforeForget = try await harness.records().count

        try await harness.forget(Self.room)
        let counts = try await harness.drain()

        #expect(beforeForget == 3)
        #expect(try await harness.records().map(\.event) == [kept.id.rawValue])
        #expect(try await harness.events(withWord: "secret") == [kept.id.rawValue])
        #expect(try await harness.events(withField: .conversation(Self.room)).isEmpty)
        #expect(counts.removed == 2)
        await harness.close()
    }
}
