internal import AppKit
internal import FabricCore
internal import FabricPresentation
internal import FabricSync
internal import FabricTextLayout

/// Anchored updates (ES 1.8.5): applying a new list of rows, a new width or a new row context without moving what the
/// user reads, and giving focus back to the same item when its view was replaced.
extension TimelineViewController {
    /// Applies `target` to the table in one update, keeping the reading position and the focused item.
    func apply(_ target: [TimelineItem], context: TimelineRowContext, width: LayoutWidth, model: TimelineModel) {
        let before = captureAnchor(model: model)
        let diff = ListDiffer.diff(from: displayed, to: target)
        let plan = TableUpdatePlan(from: displayed.map(\.id), to: target.map(\.id), diff: diff)
        let arrivals = newArrivals(in: target)
        var nextHeights: [TimelineRowID: CGFloat] = [:]
        nextHeights.reserveCapacity(target.count)
        for item in target {
            if environment.textLayout.textRow(for: item, width: width) != nil,
                environment.textLayout.textHeight(of: item, in: model.key, width: width) == nil
            {
                statistics.unmeasuredInserts += 1
            }
            nextHeights[item.id] = height(of: item, width: width, key: model.key)
        }
        let contextChanged = context.backward != rowContext.backward || context.freshness != rowContext.freshness
        displayed = target
        heights = nextHeights
        heightsWidth = .width(width)
        rowContext = context
        revision &+= 1
        table.beginUpdates()
        plan.apply(to: table)
        table.endUpdates()
        reconfigure(rows: IndexSet(plan.updates))
        table.noteHeightOfRows(withIndexesChanged: IndexSet(plan.updates))
        if contextChanged {
            reconfigureGapRows()
        }
        restore(before)
        statistics.applications += 1
        if !arrivals.isEmpty, case .unpinned = before.edge {
            newMessagesPill.isHidden = false
        }
        announce(arrivals)
        viewportChanged()
    }

    /// Applies a changed history state or freshness to the gap rows only.
    func refreshContext(_ context: TimelineRowContext) {
        guard context.backward != rowContext.backward || context.freshness != rowContext.freshness else {
            return
        }
        rowContext = context
        reconfigureGapRows()
    }

    /// Applies heights measured at a new width to every row in one anchored update.
    func refreshHeights(width: LayoutWidth, model: TimelineModel) {
        let before = captureAnchor(model: model)
        for item in displayed {
            heights[item.id] = height(of: item, width: width, key: model.key)
        }
        heightsWidth = .width(width)
        table.noteHeightOfRows(withIndexesChanged: IndexSet(integersIn: 0..<displayed.count))
        reconfigure(rows: IndexSet(integersIn: 0..<displayed.count))
        restore(before)
        viewportChanged()
    }

    /// The width changed: during a live resize the visible rows are measured now, on the main actor; otherwise, and
    /// at the end of the resize, every row is measured off-main and applied in one anchored update.
    func widthMayHaveChanged() {
        guard let model, let width = layoutWidth, heightsWidth != .width(width), !displayed.isEmpty else {
            return
        }
        guard view.inLiveResize else {
            requestFrame()
            return
        }
        let visible = table.rows(in: scrollView.contentView.documentVisibleRect)
        var changed = IndexSet()
        for index in visible.lowerBound..<visible.upperBound where displayed.indices.contains(index) {
            let item = displayed[index]
            guard let row = environment.textLayout.textRow(for: item, width: width) else {
                continue
            }
            let text = environment.textLayout.measureNow(row, in: model.key)
            heights[item.id] = TimelineRowMetrics.height(of: item, textHeight: text)
            changed.insert(index)
        }
        table.noteHeightOfRows(withIndexesChanged: changed)
    }

    /// Whether the viewport's bottom is within 2 pt of the last row.
    var isPinnedToLiveEdge: Bool {
        let visible = scrollView.contentView.documentVisibleRect
        return visible.maxY >= table.bounds.height - Self.liveEdgeSlack
    }

    /// Scrolls to the last row.
    func scrollToLiveEdge() {
        let clip = scrollView.contentView
        let y = max(table.bounds.height - clip.bounds.height, 0)
        clip.scroll(to: NSPoint(x: 0, y: y))
        scrollView.reflectScrolledClipView(clip)
    }

    /// Records what the user reads before an update: the live-edge pin, the first fully visible row with its offset,
    /// and the focused row's view.
    private func captureAnchor(model: TimelineModel) -> AnchorCapture {
        let visible = scrollView.contentView.documentVisibleRect
        let focusedView = focus.row.flatMap(index(of:)).flatMap { table.rowView(atRow: $0, makeIfNecessary: false) }
        let edge: LiveEdgePin =
            if displayed.isEmpty {
                switch model.anchor {
                case .liveEnd, .before, .after: .pinned
                case .around(let event): .centering(event)
                }
            } else {
                isPinnedToLiveEdge ? .pinned : .unpinned
            }
        let range = table.rows(in: visible)
        var anchor = ReadingAnchor.none
        for index in range.lowerBound..<range.upperBound where displayed.indices.contains(index) {
            let rect = table.rect(ofRow: index)
            if rect.minY >= visible.minY || index == range.upperBound - 1 {
                anchor = .row(displayed[index].id, offset: rect.minY - visible.minY)
                break
            }
        }
        return AnchorCapture(edge: edge, anchor: anchor, focusedView: focusedView)
    }

    /// Scrolls so the anchor keeps its offset (or stays pinned, or centres a focused event), in the same run-loop pass
    /// as the update, and re-posts focus.
    private func restore(_ before: AnchorCapture) {
        switch (before.edge, before.anchor) {
        case (.pinned, _):
            scrollToLiveEdge()
        case (.centering(let event), _):
            if let index = index(of: .item(.event(event))) {
                let rect = table.rect(ofRow: index)
                scroll(toY: rect.midY - scrollView.contentView.bounds.height / 2)
            } else {
                scrollToLiveEdge()
            }
        case (.unpinned, .row(let id, let offset)):
            if let index = index(of: id) {
                scroll(toY: table.rect(ofRow: index).minY - offset)
            }
        case (.unpinned, .none):
            break
        }
        repostFocus(previousView: before.focusedView)
    }

    /// Scrolls the clip view to `y`, clamped to the document.
    private func scroll(toY y: CGFloat) {
        let clip = scrollView.contentView
        let maximum = max(table.bounds.height - clip.bounds.height, 0)
        clip.scroll(to: NSPoint(x: 0, y: min(max(y, 0), maximum)))
        scrollView.reflectScrolledClipView(clip)
    }

    /// Gives focus back to the focused item's new row view when the update replaced its view, and posts
    /// `focusedUIElementChanged` for it (attack R1-P16); a focused item that left the window loses focus.
    private func repostFocus(previousView: NSTableRowView?) {
        guard let row = focus.row else {
            return
        }
        guard let index = index(of: row) else {
            focus = .none
            return
        }
        guard let current = table.rowView(atRow: index, makeIfNecessary: true), current !== previousView else {
            return
        }
        switch focus {
        case .keyboard:
            table.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
        case .accessibility:
            current.setAccessibilityFocused(true)
        case .none:
            return
        }
        environment.poster.post(.focusedUIElementChanged, for: current)
        statistics.focusReposts += 1
    }

    /// Reconfigures the views of `rows` in place, keeping each view (and any focus on it).
    private func reconfigure(rows: IndexSet) {
        for index in rows {
            guard let view = table.rowView(atRow: index, makeIfNecessary: false) as? TimelineRowView, let configuration = configuration(at: index) else {
                continue
            }
            view.configure(configuration)
        }
    }

    /// Reconfigures the gap rows that are loaded, after the history state or freshness changed.
    private func reconfigureGapRows() {
        var gaps = IndexSet()
        for (index, item) in displayed.enumerated() {
            if case .gap = item.content {
                gaps.insert(index)
            }
        }
        reconfigure(rows: gaps)
    }

    /// The position of `row` among the shown rows.
    func index(of row: TimelineRowID) -> Int? {
        displayed.firstIndex { $0.id == row }
    }

    /// Messages from other people that the update appends after every row shown before (for announcements and the
    /// pill).
    private func newArrivals(in target: [TimelineItem]) -> [TimelineItem] {
        guard !displayed.isEmpty else {
            return []
        }
        let kept = Set(displayed.map(\.id))
        guard let lastKept = target.lastIndex(where: { kept.contains($0.id) }) else {
            return []
        }
        return target[(lastKept + 1)...].filter { item in
            guard let header = TimelineRowHeader.header(of: item.content) else {
                return false
            }
            switch item.content {
            case .message, .media: return header.authorship == .others
            default: return false
            }
        }
    }
}

/// What an update must keep: the live-edge pin, the reading anchor and the focused row's view.
nonisolated private struct AnchorCapture {
    /// Whether the view was pinned to the live edge.
    let edge: LiveEdgePin
    /// The first fully visible row with its offset from the viewport's top.
    let anchor: ReadingAnchor
    /// The focused row's view before the update.
    let focusedView: NSTableRowView?
}

/// Whether the viewport follows the live edge.
nonisolated private enum LiveEdgePin {
    /// Within 2 pt of the bottom: it stays at the bottom.
    case pinned
    /// Elsewhere: the reading anchor keeps its offset.
    case unpinned
    /// A first display around an event: the event is centred.
    case centering(EventId)
}

/// The row the user reads.
nonisolated private enum ReadingAnchor {
    /// No row is visible.
    case none
    /// This row, this far below the viewport's top (negative when it starts above).
    case row(TimelineRowID, offset: CGFloat)
}
