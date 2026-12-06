import AppKit
import FabricComponents
import FabricCore
import FabricPresentation
import FabricSync
import FabricTestScratchTesting
import Testing

@testable import FabricUI

/// The hover bar follows the room's rules while it shows: when a change of the room's power levels takes reacting away
/// from the account while the pointer rests on a message, the bar already showing over it drops its emoji and Add
/// Reaction at once, with no new row and no pointer move; when the rules give reacting back, they return.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct HoverBarRulesTests {
    static let room = try! RoomId("!rules-bar:example.org")

    /// Power levels where the account's level 0 may or may not send reactions.
    static func powerLevels(_ id: String, reactionLevel: Int) -> ListsMessage {
        ListsMessage(
            id, in: room, from: ListsStore.alice, type: "m.room.power_levels",
            content: #"{"users":{"@alice:example.org":100},"users_default":0,"events":{"m.reaction":\#(reactionLevel)},"events_default":0,"state_default":50,"redact":50}"#,
            at: 1_700_000_000_500, stateKey: "")
    }

    @Test func barDropsReactionsTheRulesNoLongerAllowAndTakesThemBack() async throws {
        // Arrange
        let store = try await ListsStore.make()
        try await store.join(Self.room, name: "Rules", members: [ListsStore.alice, ListsStore.bob])
        try await store.sync(
            [
                ListsMessage("$a", in: Self.room, from: ListsStore.alice, body: "first", at: 1_700_000_100_000),
                ListsMessage("$b", in: Self.room, from: ListsStore.bob, body: "second", at: 1_700_000_400_000),
            ], state: [Self.powerLevels("$open", reactionLevel: 0)])
        let window = TimelineWindow(store: store)
        _ = await window.show(Self.room)
        let timeline = window.timeline
        let id = TimelineRowID.item(.event(try EventId("$b")))
        await window.run { Self.offersReactions(timeline, id) == true }
        let row = try #require(window.rowViews().values.first { $0.item?.id == id })
        let frame = row.convert(row.bounds, to: nil)
        let pointer = PointerPath(window: window.window)
        pointer.move(to: CGPoint(x: frame.midX, y: frame.minY + 4))
        let before = Self.reactionCells(timeline)

        // Act
        try await store.sync([], state: [Self.powerLevels("$closed", reactionLevel: 50)])
        await window.run { Self.offersReactions(timeline, id) == false }
        let closed = (cells: Self.reactionCells(timeline), shows: !timeline.hoverBar.isHidden, over: timeline.hoveredItem)
        try await store.sync([], state: [Self.powerLevels("$reopened", reactionLevel: 0)])
        await window.run { Self.offersReactions(timeline, id) == true }
        let reopened = Self.reactionCells(timeline)
        window.close()
        await store.release()

        // Assert
        #expect(before == [.addReaction], "no recent emoji yet, so Add Reaction alone: \(before)")
        #expect(closed.shows && closed.over == id, "the bar stays over the message: \(closed)")
        #expect(closed.cells.isEmpty, "no reaction offered once the rules forbid it: \(closed.cells)")
        #expect(reopened == before, "\(reopened)")
    }

    /// Whether the rules the timeline shows offer reacting on the row `id`, as its bar would be built now; nil while the
    /// row is not shown.
    static func offersReactions(_ timeline: TimelineViewController, _ id: TimelineRowID) -> Bool? {
        guard let item = timeline.displayed.first(where: { $0.id == id }) else {
            return nil
        }
        return HoverBarCells.cells(for: item, context: timeline.rowContext).cells.contains(.addReaction)
    }

    /// The bar's emoji and Add Reaction cells, in order.
    static func reactionCells(_ timeline: TimelineViewController) -> [TimelineHoverBar.Cell] {
        timeline.hoverBar.cells.filter {
            switch $0 {
            case .emoji, .addReaction: true
            default: false
            }
        }
    }
}
