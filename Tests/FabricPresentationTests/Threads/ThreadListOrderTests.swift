import FabricCore
import FabricPresentation
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Testing

/// The thread list's order (the owner's report of 2026-11-24, as Slack's Threads view): the thread with the newest
/// activity first, by the time of its newest reply, whatever order the store committed the replies in.
@MainActor
@Suite(.scratchDirectory)
struct ThreadListOrderTests {
    /// Three threads whose newest replies are committed newest first, as the server's thread list stores its pages (each
    /// older page commits after the newer one): the list shows them by their newest reply's time, newest first, and the
    /// thread with the newest root but the oldest reply comes last.
    @Test func threadsListNewestReplyFirstWhateverTheCommitOrder() async throws {
        // Arrange
        let store = try await IgnoredThreadListTests.store()
        try await store.sync([
            TestMessage("$a", in: IgnoredThreadListTests.room, body: "thread a", at: 1_700_000_100_000),
            TestMessage("$b", in: IgnoredThreadListTests.room, body: "thread b", at: 1_700_000_110_000),
            TestMessage("$c", in: IgnoredThreadListTests.room, body: "thread c", at: 1_700_000_120_000),
        ])
        try await store.sync([IgnoredThreadListTests.reply("$a-reply", to: "$a", from: PresentationStore.alice, at: 1_700_000_400_000)])
        try await store.sync([IgnoredThreadListTests.reply("$b-reply", to: "$b", from: PresentationStore.alice, at: 1_700_000_300_000)])
        try await store.sync([IgnoredThreadListTests.reply("$c-reply", to: "$c", from: PresentationStore.alice, at: 1_700_000_200_000)])
        let definition = ThreadListDefinition(own: PresentationStore.own)
        let parameters = ThreadListParameters(
            room: IgnoredThreadListTests.room, rows: PageRows(clamping: 10), formatter: store.timelineContext(frames: TestFrames()).formatter)

        // Act
        let page = try await store.readers.read { snapshot throws(StoreFailure) in try definition.read(parameters, in: snapshot) }.value

        // Assert
        #expect(page.roots.map(\.id.rawValue) == ["$a", "$b", "$c"])
        await store.release()
    }
}
