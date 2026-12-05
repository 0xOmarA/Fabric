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

}
