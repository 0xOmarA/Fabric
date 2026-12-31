public import AppKit

/// The native transcript table and the geometry that keeps its row views on their measured rectangles.
open class TimelineTableSurface: NSTableView {
    /// Keep messages in a conversation and the same messages in a thread list
    /// on the same native focus path, including rows added after focus arrived.
    package private(set) var hasKeyboardFocus = false
    package var onResponderChange: () -> Void = {}

    public override func becomeFirstResponder() -> Bool {
        guard super.becomeFirstResponder() else { return false }
        hasKeyboardFocus = true
        onResponderChange()
        return true
    }

    public override func resignFirstResponder() -> Bool {
        guard super.resignFirstResponder() else { return false }
        hasKeyboardFocus = false
        onResponderChange()
        return true
    }

    /// Updates overlay placements after the rows tile.
    package var onTile: () -> Void = {}
    /// Tells the host how many loaded rows needed placement after a table update.
    package var onPlacementRepair: (Int) -> Void = { _ in }
    /// Tells the host if row views keep moving after an update.
    package var onRepeatedPlacement: () -> Void = {}

    /// A changed row height applies in the frame it is noted in. NSTableView animates it by default: after the thread
    /// panel opened, the conversation's rows measured at the new width slid to their places over a fifth of a second
    /// (the owner's report of 2026-11-24; Slack's Mac app moves nothing that way).
    override open func noteHeightOfRows(withIndexesChanged indexSet: IndexSet) {
        RowHeightChange.commit {
            super.noteHeightOfRows(withIndexesChanged: indexSet)
        }
    }

    /// A configured, empty table.
    package init() {
        super.init(frame: .zero)
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("timeline"))
        column.resizingMask = .autoresizingMask
        addTableColumn(column)
        headerView = nil
        style = .plain
        // The rows paint their own selection against the transcript's backing.
        selectionHighlightStyle = .none
        intercellSpacing = .zero
        backgroundColor = .clear
        gridStyleMask = []
        usesAutomaticRowHeights = false
        columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        allowsEmptySelection = true
        allowsMultipleSelection = false
        setAccessibilityLabel(nil)
    }

    /// Views are built in code.
    public required init?(coder: NSCoder) { nil }

    /// The height of the rows: the last one's bottom. AppKit makes the table itself at least as tall as its clip view,
    /// so a list shorter than its pane is as tall as its rows only here (`TimelineClipView` keeps those rows at the
    /// pane's bottom edge).
    package var rowsHeight: CGFloat {
        numberOfRows > 0 ? rect(ofRow: numberOfRows - 1).maxY : 0
    }

    /// Lets what floats over the rows follow them once they are tiled.
    override public func tile() {
        super.tile()
        if let clip = enclosingScrollView?.contentView as? TimelineClipView {
            clip.followRows(in: clip.bounds)
        }
        onTile()
    }

    /// How deep the table is in `beginUpdates`/`endUpdates` blocks.
    private var updateDepth = 0

    /// Starts a block of row changes.
    override public func beginUpdates() {
        updateDepth += 1
        super.beginUpdates()
    }

    /// Ends a block of row changes; once the outermost ends, has every row's rectangle computed from its height and puts
    /// every row view on its row.
    override public func endUpdates() {
        super.endUpdates()
        updateDepth = max(updateDepth - 1, 0)
        if updateDepth == 0 {
            settleRowRectangles()
            placeRowViews(afterUpdate: true)
        }
    }

    /// Asks for every row's rectangle, so a row inserted out of sight takes its real height now rather than the estimate
    /// AppKit placed the rows on screen by.
    private func settleRowRectangles() {
        for row in 0..<numberOfRows {
            _ = rect(ofRow: row)
        }
    }

    /// Lays the rows out, then puts every row view on its row.
    override public func layout() {
        super.layout()
        if let clip = enclosingScrollView?.contentView as? TimelineClipView {
            clip.followRows(in: clip.bounds)
        }
        placeRowViews()
    }

    private var defersContentPreparation = false

    /// Coalesces AppKit's viewport preparations while an opening computes its final scroll position.
    package func deferContentPreparation(during update: () -> Void) {
        let wasDeferred = defersContentPreparation
        defersContentPreparation = true
        defer { defersContentPreparation = wasDeferred }
        update()
    }

    /// Prepares the rows around a new scroll position, then puts every row view on its row.
    override public func prepareContent(in rect: NSRect) {
        guard !defersContentPreparation else { return }
        super.prepareContent(in: rect)
        placeRowViews()
    }

    /// How many row views were found off their row and put back on it, since the table was made (tests and diagnostics).
    package private(set) var rowViewsPutBack = 0

    /// Puts every loaded row view on its row's rectangle (owner's report 2026-11-16). When an update replaces a row
    /// above the rows on screen with one of another height (a message deleted there becoming its removal line; a day
    /// divider or a folded line that history arriving above gives a new identity), AppKit places the row views on screen
    /// inside `endUpdates` by an estimate of the new row's height, and when the row's real height is asked for later the
    /// rows under it move while their views do not: every row view under the replaced row stays off its row by the
    /// difference. That left a blank band where the shift began
    /// and the newest message drawn below the end of the transcript, out of reach of any scroll, until the conversation
    /// was opened again. A row view is always exactly its row's rectangle here, so one found off it after the update
    /// is put back; the moves are counted and logged with no content. Nothing is placed during an update, where the
    /// rectangles are not final.
    ///
    /// A put-back right after an update is expected in normal use: it repairs AppKit's placement of that update, once.
    /// One on a pass with no update before it means the views left their rows again on their own; when that happens on
    /// `restlessPassesBeforeAlarm` passes in a row the table says so once in the log (`rowViewsKeepLeaving`).
    package func placeRowViews(afterUpdate: Bool = false) {
        guard updateDepth == 0 else {
            return
        }
        var moved = 0
        enumerateAvailableRowViews { view, row in
            let rect = self.rect(ofRow: row)
            if view.frame != rect {
                view.frame = rect
                moved += 1
            }
        }
        if afterUpdate || moved == 0 {
            restlessPasses = 0
        } else {
            restlessPasses += 1
            if restlessPasses >= Self.restlessPassesBeforeAlarm, !rowViewsKeepLeaving {
                rowViewsKeepLeaving = true
                onRepeatedPlacement()
            }
        }
        guard moved > 0 else {
            return
        }
        rowViewsPutBack += moved
        onPlacementRepair(moved)
    }

    /// Consecutive misplaced rows that cause the table to warn the host.
    package static let restlessPassesBeforeAlarm = 5
    /// Passes in a row with no update before them that found row views off their rows.
    private var restlessPasses = 0
    /// Whether loaded rows repeatedly moved after their update finished.
    package private(set) var rowViewsKeepLeaving = false
}

/// The timeline's root view: it re-measures every row at the final width when a live resize ends (ES 1.8.5).
package final class TimelineResizeHost: NSView {
    /// Called when a live resize ends.
    package var onEndLiveResize: () -> Void = {}
    /// Whether a live resize reached the view: from `viewWillStartLiveResize` until `viewDidEndLiveResize`, which AppKit
    /// sends every view of a window resized by its edge. `inLiveResize` also answers for a split view's divider drag.
    package private(set) var liveResizing = false

    /// Notes that a live resize started.
    override package func viewWillStartLiveResize() {
        super.viewWillStartLiveResize()
        liveResizing = true
    }

    /// Notes the end of a live resize and hands it to the controller.
    override package func viewDidEndLiveResize() {
        super.viewDidEndLiveResize()
        liveResizing = false
        onEndLiveResize()
    }
}
