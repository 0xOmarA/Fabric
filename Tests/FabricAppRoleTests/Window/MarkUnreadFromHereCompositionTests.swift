import FabricAppRole
import FabricCore
import FabricPresentation
import FabricStore
import FabricSync
import FabricTestScratchTesting
@testable import FabricUI
import Foundation
import Testing

/// Mark Unread from Here composed over the production window (Slack's Mark unread): chosen on the third-newest message
/// of a read conversation through the message's own action, it moves the New line above that message, the sidebar row
/// shows the conversation unread with the messages from it counted, and the only marker the account queues is its own
/// `m.marked_unread` document: no receipt and no read marker moves, so nothing another person sees changes. Every wait
/// runs through the scene, never on the clock.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct MarkUnreadFromHereCompositionTests {
    /// The conversation.
    nonisolated static let room = try! RoomId("!room0:fabric.test")
    /// The chosen message: the third-newest of the conversation.
    static let chosen = try! EventId("$m3:fabric.test")

    /// The line goes above the chosen message, the sidebar counts it and the newer message from another person, and only
    /// the flag's publication is queued.
    @Test func markingFromTheThirdNewestMovesTheLineAndTheSidebar() async throws {
        // Arrange
        let others = (0..<5).map { index in
            SceneMessage.text("$m\(index):fabric.test", in: Self.room, body: "message \(index)", at: 1_700_000_200_000 + Int64(index) * 1_000)
        }
        let mine = SceneMessage.ownText("$mine:fabric.test", in: Self.room, body: "my answer", at: 1_700_000_300_000)
        let open = try await OpenWindow.launch(rooms: 2, extra: others + [mine])
        try await open.showRoomWithRows(Self.room)
        let window = open.window
        let target = TimelineRowID.item(.event(Self.chosen))
        await open.scene.settle { window.timeline.displayed.contains { $0.id == target } }
        let row = try #require(window.timeline.displayed.first { $0.id == target })
        let offered = TimelineRowAction.available(for: row, in: window.timeline.rowContext).contains(.markUnreadFromHere)
        let lineBefore = window.timeline.displayed.contains { $0.content == .readMarker }

        // Act
        await open.scene.settled { window.timeline.perform(.markUnreadFromHere, on: row) }
        await open.scene.settle { Self.rowAfterLine(window.timeline.displayed) == target }
        let lineAbove = Self.rowAfterLine(window.timeline.displayed)
        await open.scene.settle { Self.badge(open) != RoomBadge.none }
        let badge = Self.badge(open)
        let unread = try await Self.mainUnread(open)
        let markers = try await RoomActionsCompositionTests.markerTargets(open)
        await open.close()

        // Assert
        #expect(offered)
        #expect(!lineBefore)
        #expect(lineAbove == target)
        #expect(badge != RoomBadge.none && badge != .notCounted)
        #expect(unread == .exact(2))
        #expect(markers == ["\(Self.room.rawValue)|markedUnread"])
    }

    /// The id of the row the New line stands above, if one is shown.
    static func rowAfterLine(_ rows: [TimelineItem]) -> TimelineRowID? {
        guard let line = rows.firstIndex(where: { $0.content == .readMarker }), rows.indices.contains(line + 1) else {
            return nil
        }
        return rows[line + 1].id
    }

    /// The conversation's row badge in the window's sidebar.
    static func badge(_ open: OpenWindow) -> RoomBadge? {
        open.session.list.displayed.first { $0.id == room }?.badge
    }

    /// The conversation's stored main unread count.
    static func mainUnread(_ open: OpenWindow) async throws -> UnreadCount? {
        let room = Self.room
        return try await open.scene.read(open.account.key) { snapshot throws(StoreFailure) -> UnreadCount? in
            guard case .counted(let counts) = try UnreadRead.counts(of: room, account: AppScene.me, in: snapshot) else {
                return nil
            }
            return counts.main.unread
        }
    }
}
