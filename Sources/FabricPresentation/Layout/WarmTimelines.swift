package import FabricCore
internal import FabricStore
package import FabricSync

/// The last window of the most recently shown rooms, so switching back to one of them shows its rows at once while
/// the fresh read runs (ES 1.8.5: "a warm room (items and layouts for 5 rooms, heights for 10) shows at once").
///
/// The room and row caps bound the stored items as more rooms open (C77).
package final class WarmTimelines {
    /// Rooms whose windows stay cached.
    package static let rooms = 5

    /// Shared by the background reads for these windows, including their opening reads.
    let documents = TimelineDocuments()

    /// The windows, least recently used first.
    private struct Page {
        let window: LoadedTimeline
        let visibility: ActivityLineVisibility
        let changed: CommitLatch
    }
    private var store = RecencyStore<TimelineKey, Page>(capacity: WarmTimelines.rooms)
    /// The conversation intros last read for the same rooms, so a room shown again draws its intro with its rows.
    private var intros = RecencyStore<TimelineKey, TranscriptIntro>(capacity: WarmTimelines.rooms)

    /// An empty cache.
    package init() {}

    /// Keeps `loaded` as the warm window of `timeline`.
    func remember(_ loaded: LoadedTimeline, for timeline: TimelineKey, visibility: ActivityLineVisibility, changed: CommitLatch) {
        store.set(Page(window: loaded, visibility: visibility, changed: changed), for: timeline)
    }

    /// The same room, account, thread and activity settings, with no changes to
    /// its messages, their visibility or trust since the last display.
    package func window(for timeline: TimelineKey, visibility: ActivityLineVisibility) -> LoadedTimeline? {
        guard let page = store.touch(timeline), page.visibility == visibility, !page.changed.isSet else { return nil }
        return page.window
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
        store.values.reduce(0) { $0 + $1.window.value.items.count }
    }
}
