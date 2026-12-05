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
/// never no row and never a part. A DM visible in both lists keeps its transcript. (Measured on develop: the rail's chosen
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

    /// A shared DM keeps its transcript. A Home channel gives way to the unselected DMs page and returns on Home.
    @Test(arguments: [true, false])
    func homeToDirectMessagesAndBackNeverShowsAnEmptyList(startInDM: Bool) async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 4, messages: 3) { scene, account in
            try await scene.syncGlobalAccountData(
                type: "m.direct", content: #"{"@alice:fabric.test":["!room2:fabric.test","!room3:fabric.test"]}"#, in: account.key)
        }
        await open.waitUntilOwned()
        let selected = open.rooms[startInDM ? 2 : 0]
        try await open.showRoomWithRows(selected)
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
            let destination = tab == .directMessages && !startInDM ? nil : selected
            await open.scene.settle {
                record()
                return open.session.listView.tab == tab && open.session.shownRoom == destination
                    && (open.window.timeline.table.numberOfRows == 0) == (destination == nil)
            }
            _ = await open.scene.rest()
            record()
        }
        await open.close()

        // Assert
        #expect(!frames.contains { $0.contains("list 0") || $0.contains("no list") }, "\(frames)")
        if startInDM {
            #expect(!frames.contains { $0.hasSuffix("conversation 0") }, "The selected DM must keep its rows: \(frames)")
        }
        let counts = Set(frames.compactMap { frame in frame.split(separator: " ").dropFirst(2).first.flatMap { Int($0.trimmingCharacters(in: .punctuationCharacters)) } })
        #expect(
            counts == [12, 2],
            "Home's twelve rows (the Threads and Directories links, their rule, the empty Favourites with its hint, and Rooms with its Add row) or the DMs' two, never another count: \(frames)")
        #expect(sidebarWidths.allSatisfy { abs($0 - sidebarWidth) < 1 }, "The same divider position holds through every frame: \(sidebarWidths)")
    }
}
