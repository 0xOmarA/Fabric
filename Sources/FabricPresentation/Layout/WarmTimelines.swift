package import FabricRichText
package import FabricTextLayout

/// The last window of the most recently shown rooms, so switching back to one of them shows its rows at once while
/// the fresh read runs (ES 1.8.5: "a warm room (items and layouts for 5 rooms, heights for 10) shows at once").
///
/// Only five windows are kept, each at most 400 rows, so reopening rooms never grows memory with the number of
/// rooms opened (C77).
package final class WarmTimelines {
    /// Rooms whose windows stay cached.
    package static let rooms = 5

    /// Shared by the background reads for these windows, including their opening reads.
    let documents = TimelineDocuments()

    /// The windows, least recently used first.
    private var store = RecencyStore<TimelineKey, LoadedTimeline>(capacity: WarmTimelines.rooms)
    /// The conversation intros last read for the same rooms, so a room shown again draws its intro with its rows.
    private var intros = RecencyStore<TimelineKey, TranscriptIntro>(capacity: WarmTimelines.rooms)

    /// An empty cache.
    package init() {}

    /// Keeps `loaded` as the warm window of `timeline`.
    package func remember(_ loaded: LoadedTimeline, for timeline: TimelineKey) {
        store.set(loaded, for: timeline)
    }

    /// The warm window of `timeline`, marking it recently used; nil when the room is cold.
    package func window(for timeline: TimelineKey) -> LoadedTimeline? {
        store.touch(timeline)
    }

    /// Keeps `intro` as the last intro read for `timeline`.
    package func remember(_ intro: TranscriptIntro, for timeline: TimelineKey) {
        intros.set(intro, for: timeline)
    }

    /// The last intro read for `timeline`, marking it recently used; nil when none is kept.
    package func intro(for timeline: TimelineKey) -> TranscriptIntro? {
        intros.touch(timeline)
    }

    /// The rooms held.
    package var roomCount: Int {
        store.count
    }

    /// The rows held across rooms.
    package var itemCount: Int {
        store.values.reduce(0) { $0 + $1.output.items.count }
    }
}

/// Measures timeline rows off the main actor and keeps the results in the layout caches (ES 1.8.5: heights are
/// measured before a row is inserted and `heightOfRow` is a cache lookup).
///
/// Only text rows are measured here; the table gives every other row kind its fixed or reserved height (media
/// reservations, ES 1.5.5).
package final class RowMeasurer {
    /// Measured heights.
    package let heights: HeightCache
    /// Prepared lines.
    package let prepared: PreparedTextCache
    /// Names pills show.
    private let names: any MentionNameLookup

    /// A measurer over the two caches.
    package init(heights: HeightCache, prepared: PreparedTextCache, names: any MentionNameLookup = NoMentionNames()) {
        self.heights = heights
        self.prepared = prepared
        self.names = names
    }

    /// The heights of the text rows of `items` at `width` in `style`: cached ones looked up, the rest measured in
    /// one batch off the main actor and stored.
    package func measure(_ items: [TimelineItem], in timeline: TimelineKey, width: LayoutWidth, style: StyleSheet) async -> [TimelineRowID: Double] {
        var heightsByRow: [TimelineRowID: Double] = [:]
        var missing: [PendingMeasurement] = []
        for item in items {
            guard case .item(let identity) = item.id, case .message(let message) = item.content else {
                continue
            }
            let key = LayoutKey(
                item: identity, revision: ContentRevision(message.document), width: width, style: style.revision, details: .allCollapsed)
            if let cached = heights.measurement(for: key, in: timeline) {
                heightsByRow[item.id] = cached.height
            } else {
                missing.append(PendingMeasurement(row: item.id, key: key, document: message.document))
            }
        }
        guard !missing.isEmpty else {
            return heightsByRow
        }
        let requests = missing.map { LayoutRequest(document: $0.document, width: width, style: style, names: names, details: .allCollapsed) }
        let measured = await TextLayoutEngine.measure(requests)
        for (pending, measurement) in zip(missing, measured) {
            heights.store(measurement, for: pending.key, in: timeline)
            heightsByRow[pending.row] = measurement.height
        }
        return heightsByRow
    }

    /// Prepares the lines of the text rows of `items` that the table is about to draw and keeps them in the prepared
    /// cache: cached ones are reused, the rest typeset in one batch off the main actor (backbone 6.5: the lines come
    /// back once with `sending` and are cached only here, on the main actor). Returns how many rows have lines.
    package func prepare(_ items: [TimelineItem], in timeline: TimelineKey, width: LayoutWidth, style: StyleSheet) async -> Int {
        var ready = 0
        var missing: [PendingMeasurement] = []
        for item in items {
            guard case .item(let identity) = item.id, case .message(let message) = item.content else {
                continue
            }
            let key = LayoutKey(
                item: identity, revision: ContentRevision(message.document), width: width, style: style.revision, details: .allCollapsed)
            if prepared.text(for: key, in: timeline) != nil {
                ready += 1
            } else {
                missing.append(PendingMeasurement(row: item.id, key: key, document: message.document))
            }
        }
        guard !missing.isEmpty else {
            return ready
        }
        let requests = missing.map { LayoutRequest(document: $0.document, width: width, style: style, names: names, details: .allCollapsed) }
        let texts = await TextLayoutEngine.prepare(requests)
        for (pending, text) in zip(missing, texts) {
            prepared.store(text, for: pending.key, in: timeline)
            heights.store(text.measurement, for: pending.key, in: timeline)
            ready += 1
        }
        return ready
    }
}

/// A row waiting to be measured.
private struct PendingMeasurement {
    /// The row.
    let row: TimelineRowID
    /// Its layout key.
    let key: LayoutKey
    /// Its document.
    let document: RichDocument
}
