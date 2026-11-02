import FabricPresentation
import FabricStore
import FabricUI
import Testing

/// Runs the frames of one gallery model by hand until a condition holds, and records a failure at once when the
/// gallery's work has stopped without it (docs/TESTING.md 2: absence is asserted at quiescence), instead of leaving the
/// test parked until the runner's hang guard ends it.
///
/// The gallery's work is finite and each piece of it ends in an event the driver sees: a commit the query has not
/// drained yet makes its listener ask for a frame, a running read asks for one when it ends, and the model's history
/// requests and evictions end without needing a frame (`GalleryModel.settled()`). The driver counts the commits the
/// query was told of on its own subscription with the query's interest, taken with the model on the main actor while
/// no commit is in flight, so its count and the query's `recordsDrained` cover the same records; the feed delivers a
/// record to both inside the commit, before the store call returns. When no frame is asked for, every published record
/// was drained, no read runs and the model's own tasks have ended, nothing further happens without a new stimulus, and
/// a condition that still fails never holds: the outcome does not depend on scheduling.
///
/// ```swift
/// let gallery = GalleryDriver(frames: frames, feed: store.feed) { GalleryModel(context: context, room: room) }
/// await gallery.run("the four files are listed") { gallery.model.content.entries.count == 4 }
/// ```
@MainActor
final class GalleryDriver {
    /// The frames the model's query asks for (shared by every gallery of a test).
    let frames: GalleryFrames
    /// The gallery under test.
    let model: GalleryModel
    /// A subscription with the query's interest, which receives every record the query's own mailbox receives.
    private let published: ChangeSubscription
    /// The records `published` delivered so far.
    private var publishedCount = 0
    /// The query's tasks with no read running: its listener.
    private let listening: Int

    /// A driver for the model `make` builds over `feed` and `frames`; the subscription is taken just before it, with
    /// no commit in flight, so both see the same records.
    init(frames: GalleryFrames, feed: ChangeFeed, _ make: () -> GalleryModel) {
        self.frames = frames
        published = feed.subscribe(GalleryDefinition(own: GalleryStore.own).interest)
        model = make()
        listening = model.queryTasks
    }

    /// Runs frames until `done` holds, or records that the gallery settled before `event` and returns.
    func run(_ event: Comment, sourceLocation: SourceLocation = #_sourceLocation, until done: () -> Bool) async {
        while !done(), !Task.isCancelled {
            if frames.hasRequests {
                frames.tick()
                continue
            }
            publishedCount += published.drain().count
            if publishedCount > model.statistics.recordsDrained || model.queryTasks > listening {
                await frames.nextRequest()
            } else if model.runningTasks > model.queryTasks {
                await model.settled()
            } else {
                Issue.record("the gallery settled before \(event)", sourceLocation: sourceLocation)
                return
            }
        }
    }
}
