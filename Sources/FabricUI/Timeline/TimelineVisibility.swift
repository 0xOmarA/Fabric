package import AppKit
package import FabricPresentation

/// Which timeline rows are at least half visible, and since when (ES 1.8.12): the `timeline` part of the attention
/// facts.
///
/// The timeline controller hands it the row frames it already computed for the frame (no extra layout pass). A row
/// keeps the instant it became at least half visible for as long as it stays so; a row that drops below half loses
/// it and starts again when it comes back. Because the instant is published rather than a "seen" flag, a row that
/// stays visible needs no further frame for the receipt gate's 1 s dwell to complete.
///
/// ```swift
/// var visibility = TimelineVisibility()
/// let rows = visibility.update(frames, viewport: clip.documentVisibleRect, at: clock.now())
/// ```
nonisolated package struct TimelineVisibility {
    /// The fraction of a row's height that must be inside the viewport.
    package static let visibleFraction = 0.5

    /// When each visible row became visible.
    private var since: [TimelineRowID: ContinuousClock.Instant] = [:]

    /// No row visible yet.
    package init() {}

    /// The rows of `frames` that are at least half inside `viewport` now, in display order, each with the instant it
    /// became so; rows that left the viewport are forgotten.
    package mutating func update(_ frames: [RowFrame], viewport: NSRect, at now: ContinuousClock.Instant) -> [VisibleRow] {
        var visible: [VisibleRow] = []
        var kept: [TimelineRowID: ContinuousClock.Instant] = [:]
        for frame in frames where Self.isHalfVisible(frame.rect, in: viewport) {
            let instant = since[frame.item.id] ?? now
            kept[frame.item.id] = instant
            visible.append(VisibleRow(item: frame.item, since: instant))
        }
        since = kept
        return visible
    }

    /// Forgets every row (the timeline was hidden or replaced).
    package mutating func reset() {
        since.removeAll()
    }

    /// Whether at least half of `rect`'s height lies inside `viewport`.
    package static func isHalfVisible(_ rect: NSRect, in viewport: NSRect) -> Bool {
        guard rect.height > 0 else {
            return false
        }
        let overlap = min(rect.maxY, viewport.maxY) - max(rect.minY, viewport.minY)
        return overlap >= rect.height * visibleFraction
    }
}

/// A row with its frame in the table's coordinates.
nonisolated package struct RowFrame {
    /// The row's item.
    package let item: TimelineItem
    /// Its frame.
    package let rect: NSRect

    /// A frame from its parts.
    package init(item: TimelineItem, rect: NSRect) {
        self.item = item
        self.rect = rect
    }
}

/// A row at least half visible, with the instant it became so.
nonisolated package struct VisibleRow {
    /// The row's item.
    package let item: TimelineItem
    /// When it became at least half visible without interruption.
    package let since: ContinuousClock.Instant
}
