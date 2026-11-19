import AppKit
import FabricAppRole
import FabricCore
import FabricPresentation
import FabricSync
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// The window resized across the widths where its panes collapse, frame by frame (the owner's report of 2026-11-18,
/// "the app seems to be full of these flickers"): with a thread open beside the conversation, from 1440 pt down to the
/// window's minimum and back, 10 pt a step as a drag goes, the frame each width draws shows the conversation's messages
/// (or the thread in the conversation card's place, below the width that holds both), and the thread card, while it
/// shows, its thread: never a pane that shows no row.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct ResizeFramesCompositionTests {
    /// What `window` draws now: the conversation's drawn rows (nil while its card is not shown) and the thread card's
    /// (nil while it is not shown), with the list pane's state.
    static func frame(of window: MainWindowController) -> String {
        let conversation = window.timeline.view.isHiddenOrHasHiddenAncestor || window.timeline.view.visibleRect.isEmpty
            ? "no conversation" : "conversation \(drawn(window.timeline))"
        let card = window.split.isRightCardShown ? "card \(drawn(window.threadCard.timeline))" : "no card"
        let list = window.sidebar.view.isHiddenOrHasHiddenAncestor || window.sidebar.view.visibleRect.isEmpty ? "no list" : "list"
        return "\(list), \(conversation), \(card)"
    }

    /// How many rows `timeline` draws in its visible part.
    static func drawn(_ timeline: TimelineViewController) -> Int {
        timeline.table.rows(in: timeline.table.visibleRect).length
    }

    /// Down from 1440 pt to the minimum and back up: every width's frame draws rows in each pane it shows.
    @Test func resizingAcrossTheCollapseWidthsNeverShowsAPaneWithoutRows() async throws {
        // Arrange
        let open = try await ThreadCardCompositionTests.launch(replies: 3, laterMessages: 12)
        await open.waitUntilOwned()
        try await open.showRoomWithRows(open.rooms[0])
        let window = open.window
        let nsWindow = try #require(window.window)
        NarrowWindowRightCardTests.resize(nsWindow, to: 1440)
        try await ThreadCardCompositionTests.openFromRepliesBar(open, rows: 4)
        await open.scene.settle { window.split.isRightCardShown }
        let down = NarrowWindowRightCardTests.widths(of: nsWindow)
        var faults: [String] = []
        var states: [String] = []
        var last = ""
        let look = { (width: CGFloat, when: String) in
            let now = Self.frame(of: window)
            if last != now {
                last = now
                states.append("\(Int(width)) \(when): \(now)")
            }
            if now.contains("conversation 0") || now.contains("card 0") {
                faults.append("\(Int(width)) \(when): \(now)")
            }
        }

        // Act
        for width in down + down.reversed() {
            await open.scene.settled {
                NarrowWindowRightCardTests.resize(nsWindow, to: width)
                look(width, "at once")
            }
            look(width, "at rest")
        }
        await open.close()

        // Assert
        #expect(faults.isEmpty, "\(faults.prefix(12)); states \(states.prefix(30))")
    }
}
