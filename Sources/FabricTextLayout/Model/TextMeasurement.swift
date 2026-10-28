package import FabricRichText

/// The `Sendable` result of measuring one item (ES 1.7.8): what the timeline needs to size a row and to route
/// clicks before the item's lines exist on the main actor.
///
/// `TextLayoutEngine.measure` computes these in parallel; the presentation layer caches them by layout key.
/// They are plain values, so measuring the same request on any thread yields an equal measurement.
package struct TextMeasurement: Sendable, Hashable {
    /// Height in points, rounded up to a whole point so rows never straddle pixels.
    package let height: Double
    /// Number of lines.
    package let lineCount: Int
    /// Link, mention, spoiler and disclosure hit regions with their targets, in document order.
    package let interactiveRegions: [InteractiveRegion]
}

/// A part of the laid-out text that reacts to clicks, keyboard activation and accessibility actions.
package struct InteractiveRegion: Sendable, Hashable {
    /// What activating the region does.
    package let target: RegionTarget
    /// The text the region covers, snapped to grapheme clusters.
    package let range: TextRange
    /// Where the region is drawn: one rectangle per line and direction run it covers, in the text's flipped
    /// coordinate space.
    package let rects: [LayoutRect]

    /// Whether `point` falls inside one of the region's rectangles.
    package func contains(_ point: LayoutPoint) -> Bool {
        rects.contains { $0.contains(point) }
    }
}

/// What an interactive region leads to.
package enum RegionTarget: Sendable, Hashable {
    /// A web link; its disclosure says whether the shown text names another host, so opening it confirms the real
    /// target first (ES 1.7.4).
    case link(LinkTarget)
    /// A pill: a user, room, event or `@room`, with the action a `matrix:` URI asked for where it applies (`join` on a
    /// room, `chat` on a user), so activating it carries the intent to the window's link path; Fabric's own pills have
    /// none.
    case mention(MentionTarget, action: MatrixURIAction? = nil)
    /// A spoiler, revealed in place; revealing changes no geometry because the text is laid out either way.
    case spoiler(SpoilerID)
    /// The summary of a `details` block; activating it re-lays out the item with the block toggled.
    case disclosure(DetailsID)
}

/// A spoiler of one document: its position among the document's spoilers in reading order.
///
/// Only layout makes these, so an identifier always names a spoiler that exists in the document it came from.
package struct SpoilerID: Sendable, Hashable {
    /// Zero-based position among the document's spoilers.
    package let ordinal: Int
}

/// A `details` block of one document: its position among the document's `details` blocks in reading order.
///
/// The timeline reads it from a `.disclosure` region and puts it into `DetailsDisclosure.expanded` to open the
/// block, so an identifier always names a block of the document it came from.
package struct DetailsID: Sendable, Hashable {
    /// Zero-based position among the document's `details` blocks.
    package let ordinal: Int
}
