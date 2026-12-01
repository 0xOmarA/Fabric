import AppKit
import FabricAppRole
import FabricCore
import FabricPresentation
import FabricSync
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// The rail's Home and DMs, frame by frame (the owner's report of 2026-11-18, "the app seems to be full of these
/// flickers"): from Home to DMs and back, the list shows one view's rows or the other's in every frame, all of them,
/// never no row and never a part, and the conversation shown keeps its rows. (Measured on develop: the rail's chosen
/// tile changes a frame before the list, whose rows and header change together in its next frame.)
@MainActor
@Suite(.serialized, .scratchDirectory)
struct ListViewSwitchFramesCompositionTests {
    /// What the window shows now: the list's view and rows, and the conversation's rows.
    static func frame(of open: OpenWindow) -> String {
        open.window.window?.contentView?.layoutSubtreeIfNeeded()
        let list = open.session.list
        let rows = list.view.isHiddenOrHasHiddenAncestor ? "no list" : "list \(list.table.numberOfRows)"
        return "\(open.session.listView.tab) \(rows), conversation \(open.window.timeline.table.numberOfRows)"
    }

    /// Four conversations, the last two direct ones with Alice, the first shown: Home, DMs, Home.
    @Test func homeToDirectMessagesAndBackNeverShowsAnEmptyList() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 4, messages: 3) { scene, account in
            try await scene.syncGlobalAccountData(
                type: "m.direct", content: #"{"@alice:fabric.test":["!room2:fabric.test","!room3:fabric.test"]}"#, in: account.key)
        }
        await open.waitUntilOwned()
        try await open.showRoomWithRows(open.rooms[0])
        let rail = open.window.shell.rail
        let split = open.window.split
        split.resizeList(by: 1)
        let sidebarWidth = split.listItem.viewController.view.frame.width
        var sidebarWidths: [CGFloat] = []
        var frames: [String] = []
        let record = {
            let now = Self.frame(of: open)
            sidebarWidths.append(split.listItem.viewController.view.frame.width)
            if frames.last != now {
                frames.append(now)
            }
        }
        record()

        // Act
        for (tile, tab) in [(1, RailTab.directMessages), (0, RailTab.home)] {
            let button = rail.tabTiles[tile]
            button.sendAction(button.action, to: button.target)
            record()
            await open.scene.settle {
                record()
                return open.session.listView.tab == tab
            }
            _ = await open.scene.rest()
            record()
        }
        await open.close()

        // Assert
        #expect(!frames.contains { $0.contains("list 0") || $0.contains("no list") || $0.hasSuffix("conversation 0") }, "\(frames)")
        let counts = Set(frames.compactMap { frame in frame.split(separator: " ").dropFirst(2).first.flatMap { Int($0.trimmingCharacters(in: .punctuationCharacters)) } })
        #expect(counts == [6, 2], "Home's six rows or the DMs' two, never another count: \(frames)")
        #expect(sidebarWidths.allSatisfy { abs($0 - sidebarWidth) < 1 }, "The same divider position holds through every frame: \(sidebarWidths)")
    }
}
