import FabricCore
import FabricPresentation
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Foundation
import Testing

/// A window sized by the rows the list draws (ES 1.8.5; DC 7.8): a window of history that draws too few rows grows from
/// its own rows and drops none, toward newer rows from its own first row and toward older rows from its own last row.
@MainActor
@Suite(.scratchDirectory)
struct DrawnRowWindowTests {
    /// The room.
    static let room = try! RoomId("!drawn:example.org")
    /// The first message's time.
    static let start: Int64 = 1_756_000_000_000

    /// A window opened around a join in the middle of 450 joins draws one folded line; asked for newer rows it grows
    /// from its own first row, which it keeps, and holds more rows than before.
    @Test func growingTowardNewerRowsKeepsTheWindowsOwnFirstRow() async throws {
        // Arrange
        let (store, model, frames) = try await Self.openAroundAJoin()
        let before = try Self.cursors(of: model)

        // Act
        model.loadNewer()
        await frames.run { model.statistics.applications == 2 }
        let after = try Self.cursors(of: model)

        // Assert
        #expect(after.first == before.first)
        #expect(after.count > before.count)
        #expect(after.prefix(before.count).elementsEqual(before))
        await store.release()
    }

    /// The same window asked for older rows grows from its own last row, which it keeps, and holds more rows than before.
    @Test func growingTowardOlderRowsKeepsTheWindowsOwnLastRow() async throws {
        // Arrange
        let (store, model, frames) = try await Self.openAroundAJoin()
        let before = try Self.cursors(of: model)

        // Act
        model.loadOlder()
        await frames.run { model.statistics.applications == 2 }
        let after = try Self.cursors(of: model)

        // Assert
        #expect(after.last == before.last)
        #expect(after.count > before.count)
        #expect(after.suffix(before.count).elementsEqual(before))
        await store.release()
    }

    /// A store of 200 messages, 450 joins and 200 messages, and a model opened around the 226th join, its first window
    /// read: one folded line, short of the live end.
    static func openAroundAJoin() async throws -> (PresentationStore, TimelineModel, TestFrames) {
        let store = try await PresentationStore.make()
        try await store.join(room, name: "Drawn", members: [PresentationStore.alice])
        let joined = start + 86_400_000 * 18
        let events =
            (0..<200).map { TestMessage("$m\($0)", in: room, body: "message \($0)", at: start + Int64($0) * 1_000) }
            + (0..<450).map { index in
                let person = try! UserId("@p\(index):example.org")
                return TestMessage(
                    "$j\(index)", in: room, from: person, type: "m.room.member", extra: #","state_key":"\#(person.rawValue)""#,
                    content: #"{"membership":"join","displayname":"Person \#(index)"}"#, at: joined + Int64(index) * 1_000)
            }
            + (200..<400).map { TestMessage("$m\($0)", in: room, body: "message \($0)", at: joined + 86_400_000 + Int64($0) * 1_000) }
        for first in stride(from: 0, to: events.count, by: 500) {
            try await store.sync(Array(events[first..<min(first + 500, events.count)]))
        }
        let frames = TestFrames()
        let model = TimelineModel(context: store.timelineContext(frames: frames), room: room, thread: .main, anchor: .around(try EventId("$j225")))
        await frames.run { model.statistics.applications == 1 }
        return (store, model, frames)
    }

    /// The cursors of `model`'s window, oldest first.
    static func cursors(of model: TimelineModel) throws -> [RowCursorPosition] {
        guard case .loaded(let loaded) = model.content else {
            throw DrawnRowWindowError.notLoaded
        }
        return loaded.output.cursors
    }
}

/// Why a window could not be read in a test.
enum DrawnRowWindowError: Error {
    /// The window holds no rows yet.
    case notLoaded
}
