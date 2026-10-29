import FabricCore
import FabricE2EE
import FabricPresentation
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Foundation
import Testing

/// The per-frame pipeline of a list view model over a real account store (ES 1.8.3; PERF-07, Law 19, Law 21):
/// a burst of commits becomes one reader hop and one application, and a result of an older query is discarded.
@MainActor
@Suite(.scratchDirectory, .timeLimit(.minutes(1)))
struct RoomListUpdateTests {
    /// The rooms of the store.
    static let rooms = (0..<20).map { try! RoomId("!room\($0):example.org") }

    /// Thirty sync commits that touch twenty rooms arrive before a frame: the frame drains all thirty records and
    /// starts exactly one reader hop, and the one application that follows shows every room's newest message.
    @Test func viewModelUpdateUsesOneReaderTransaction() async throws {
        // Arrange
        let store = try await PresentationStore.make()
        for (index, room) in Self.rooms.enumerated() {
            try await store.join(room, name: "Room \(index)", members: [PresentationStore.alice])
        }
        let reader = CountingReader(store.readers)
        let frames = TestFrames()
        let model = RoomListModel(
            own: PresentationStore.own, reader: reader, feed: store.feed, scheduler: frames, freshness: FreshnessBoard(),
            locale: Locale(identifier: "en_US_POSIX"))
        await frames.run { model.statistics.applications == 1 }
        let readsBefore = reader.reads
        let drainedBefore = model.statistics.recordsDrained

        // Act
        for commit in 0..<30 {
            let room = Self.rooms[commit % Self.rooms.count]
            try await store.sync([TestMessage("$m\(commit)", in: room, body: "message \(commit)", at: 1_700_000_100_000 + Int64(commit))])
        }
        await frames.run { model.statistics.applications == 2 }
        let previews = Dictionary(uniqueKeysWithValues: model.content.items.map { ($0.id, $0.preview) })

        // Assert
        #expect(reader.reads - readsBefore == 1)
        #expect(model.statistics.readsStarted == 2)
        #expect(model.statistics.recordsDrained - drainedBefore == 30)
        #expect(model.content.items.count == 20)
        #expect(previews[Self.rooms[0]] == .text(UserText("message 20")))
        #expect(previews[Self.rooms[9]] == .text(UserText("message 29")))
        #expect(previews[Self.rooms[10]] == .text(UserText("message 10")))
        #expect(model.content.items.first?.id == Self.rooms[9])
        await store.release()
    }

    /// A read for the "people" filter is held back while the user switches back to "all": the newer read is applied
    /// first, and when the held read finishes its result is discarded, so the list keeps every room instead of the
    /// empty people list.
    @Test func staleQueryResultIsDiscarded() async throws {
        // Arrange
        let store = try await PresentationStore.make()
        for (index, room) in Self.rooms.prefix(5).enumerated() {
            try await store.join(room, name: "Room \(index)")
        }
        let reader = CountingReader(store.readers)
        let frames = TestFrames()
        let model = RoomListModel(
            own: PresentationStore.own, reader: reader, feed: store.feed, scheduler: frames, freshness: FreshnessBoard(),
            locale: Locale(identifier: "en_US_POSIX"))
        await frames.run { model.statistics.applications == 1 }
        reader.holdNextRead()
        model.setFilter(.people)
        frames.tick()
        await reader.untilHeld()

        // Act
        model.setFilter(.all)
        await frames.run { model.statistics.applications == 2 }
        reader.releaseHeld()
        await frames.run { model.statistics.applications + model.statistics.discardedResults == 3 }
        frames.tick()

        // Assert
        #expect(model.filter == .all)
        #expect(model.statistics.applications == 2)
        #expect(model.statistics.discardedResults == 1)
        #expect(Set(model.content.items.map(\.id)) == Set(Self.rooms.prefix(5)))
        await store.release()
    }
}
