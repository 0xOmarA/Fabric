internal import FabricCore
package import FabricPresentation
package import FabricRichText
internal import FabricSync
package import FabricTextLayout

/// The text of timeline rows, measured and typeset off the main actor and cached on it (ES 1.7.8, 1.8.5).
///
/// Message rows and echo rows carry text; every other row has a fixed height. A row's height is measured before the
/// row is inserted, so `heightOfRow` is a cache lookup; its Core Text lines are typeset when the row is about to be
/// drawn and kept in the prepared-text cache of the five most recent rooms. Both caches are keyed by
/// `LayoutKey` (identity, content revision, width, style, open `details`), so an edit, a late decryption or a width
/// change can never reuse a stale layout.
///
/// ```swift
/// let missing = layout.unmeasured(rows, in: timeline, width: width)
/// await layout.measure(missing, in: timeline, width: width)
/// let height = layout.textHeight(of: item, in: timeline, width: width)
/// ```
package final class TimelineTextLayout {
    /// Measured heights of the ten most recent rooms.
    private let heights: HeightCache
    /// Prepared lines of the five most recent rooms.
    private let prepared: PreparedTextCache
    /// The names pills show.
    private let names: any MentionNameLookup
    /// The text size and appearance.
    package private(set) var style: StyleSheet

    /// A layout over the shared caches, styled by `style`.
    package init(heights: HeightCache, prepared: PreparedTextCache, names: any MentionNameLookup, style: StyleSheet) {
        self.heights = heights
        self.prepared = prepared
        self.names = names
        self.style = style
    }

    /// The name lookup pills and accessibility labels use.
    package var mentionNames: any MentionNameLookup {
        names
    }

    /// Switches to another text size or appearance; cached layouts of the old style stay keyed by it and are never
    /// used for the new one.
    package func restyle(_ style: StyleSheet) {
        self.style = style
    }

    /// The text of a row that carries any: a message's document or an echo's body; nil for every other row.
    package func textRow(for item: TimelineItem, width: LayoutWidth) -> TextRow? {
        let document: RichDocument
        let identity: TimelineItemID
        switch (item.id, item.content) {
        case (.item(let id), .message(let message)):
            identity = id
            document = message.document
        case (.item(let id), .outgoing(let echo)):
            guard let body = echo.body else {
                return nil
            }
            identity = id
            document = RichContent.document(plainBody: body.revealForDisplay())
        default:
            return nil
        }
        let key = LayoutKey(item: identity, revision: ContentRevision(document), width: width, style: style.revision, details: .allCollapsed)
        return TextRow(row: item.id, key: key, document: document)
    }

    /// The text height of `item` at `width` when it is measured; nil when it carries no text or is not measured yet.
    package func textHeight(of item: TimelineItem, in timeline: TimelineKey, width: LayoutWidth) -> Double? {
        guard let row = textRow(for: item, width: width) else {
            return nil
        }
        return heights.measurement(for: row.key, in: timeline)?.height
    }

    /// The text rows of `items` whose height is not cached at `width`.
    package func unmeasured(_ items: [TimelineItem], in timeline: TimelineKey, width: LayoutWidth) -> [TextRow] {
        items.compactMap { item in
            guard let row = textRow(for: item, width: width), heights.measurement(for: row.key, in: timeline) == nil else {
                return nil
            }
            return row
        }
    }

    /// Measures `rows` in one parallel batch off the main actor and caches the heights.
    package func measure(_ rows: [TextRow], in timeline: TimelineKey) async {
        guard !rows.isEmpty else {
            return
        }
        let requests = rows.map(request(for:))
        let measured = await TextLayoutEngine.measure(requests)
        for (row, measurement) in zip(rows, measured) {
            heights.store(measurement, for: row.key, in: timeline)
        }
    }

    /// Measures one row now, on the caller's actor: the visible rows during a live resize, where waiting for an
    /// off-main batch would let the rows overlap (ES 1.8.5, about 2 ms for the visible rows).
    package func measureNow(_ row: TextRow, in timeline: TimelineKey) -> Double {
        let measurement = TextLayoutEngine.measurement(of: request(for: row))
        heights.store(measurement, for: row.key, in: timeline)
        return measurement.height
    }

    /// The typeset lines of `item` at `width`, when prepared.
    package func preparedText(of item: TimelineItem, in timeline: TimelineKey, width: LayoutWidth) -> PreparedText? {
        guard let row = textRow(for: item, width: width) else {
            return nil
        }
        return prepared.text(for: row.key, in: timeline)
    }

    /// The text rows of `items` whose lines are not prepared at `width`.
    package func unprepared(_ items: [TimelineItem], in timeline: TimelineKey, width: LayoutWidth) -> [TextRow] {
        items.compactMap { item in
            guard let row = textRow(for: item, width: width), prepared.text(for: row.key, in: timeline) == nil else {
                return nil
            }
            return row
        }
    }

    /// Typesets `rows` off the main actor and caches the lines and their heights.
    package func prepare(_ rows: [TextRow], in timeline: TimelineKey) async {
        guard !rows.isEmpty else {
            return
        }
        let requests = rows.map(request(for:))
        let texts = await TextLayoutEngine.prepare(requests)
        for (row, text) in zip(rows, texts) {
            prepared.store(text, for: row.key, in: timeline)
            heights.store(text.measurement, for: row.key, in: timeline)
        }
    }

    /// The layout request of a row.
    private func request(for row: TextRow) -> LayoutRequest {
        LayoutRequest(document: row.document, width: row.key.width, style: style, names: names, details: .allCollapsed)
    }
}

/// A row's text with its cache key.
nonisolated package struct TextRow: Sendable {
    /// The row.
    package let row: TimelineRowID
    /// Its layout key.
    package let key: LayoutKey
    /// The document laid out.
    package let document: RichDocument
}
