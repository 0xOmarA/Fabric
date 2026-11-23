import FabricCore
import FabricStore
import FabricTestTime
import Synchronization
import Testing

/// The writer's priority lane (`WriteUrgency`): a background history page waits while live work (the sync stream, a
/// person's send) is announced, and goes once the last announcement ends.
struct WriteUrgencyTests {
    /// With nothing announced the history page goes at once; with two live commits announced it waits through the
    /// first's end and goes after the second's. Fails if a page went while live work was announced, or never went.
    @Test func aHistoryPageWaitsUntilNoLiveCommitIsAnnounced() async {
        // Arrange
        let time = ManualTimeSource()
        let urgency = WriteUrgency()
        let went = Mutex([String]())
        let first = urgency.begin()
        let second = urgency.begin()

        // Act
        let free = time.activity.root("test.free") {
            await WriteUrgency().yield()
            went.withLock { $0.append("free") }
        }
        let held = time.activity.root("test.held") {
            await urgency.yield()
            went.withLock { $0.append("held") }
        }
        await time.activity.quiescent()
        let whileAnnounced = went.withLock { $0 }
        first.end()
        await time.activity.quiescent()
        let afterFirst = went.withLock { $0 }
        second.end()
        await free.value
        await held.value
        let afterBoth = went.withLock { $0 }

        // Assert
        #expect(whileAnnounced == ["free"])
        #expect(afterFirst == ["free"])
        #expect(afterBoth == ["free", "held"])
        #expect(urgency.count == 0)
    }
}
