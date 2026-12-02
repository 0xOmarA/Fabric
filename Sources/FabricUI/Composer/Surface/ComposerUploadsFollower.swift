internal import AppKit
internal import FabricCore
package import FabricPresentation
internal import FabricSync

/// Keeps a card's upload pill on the uploads sent from that card (DESIGN.md 3.11.8: the pill stays while any upload
/// from the card runs): the shown timeline's `cardUploads`, given to its message box again at each of their changes.
/// It reads the model's uploads rather than the rows the table shows, which leave them out while the window is away from
/// the live end (scrolled far back, a search result, a permalink). The conversation's pane and the thread card each
/// keep one for their own box.
///
/// ```swift
/// let uploads = ComposerUploadsFollower(surface: composerSurface)
/// uploads.follow(timeline.model) // nil takes the pill away
/// ```
@MainActor
package final class ComposerUploadsFollower {
    /// The message box whose pill shows the uploads.
    private weak var surface: ComposerSurfaceView?
    /// The timeline can already be reporting an upload in a visible file card.
    private weak var timeline: TimelineViewController?
    private var scrollObservation: NotificationObservation?
    private var echoes: [TimelineItem] = []
    /// The re-reads of the followed timeline's uploads.
    private let reads = ModelTasks()
    /// The timeline model whose uploads the pill follows.
    package private(set) weak var model: TimelineModel?

    /// A follower that shows what it follows in `surface`'s pill.
    package init(surface: ComposerSurfaceView, timeline: TimelineViewController? = nil) {
        self.surface = surface
        self.timeline = timeline
        if let timeline {
            let clip = timeline.scrollView.contentView
            clip.postsBoundsChangedNotifications = true
            scrollObservation = NotificationObservation(
                center: .default, names: [NSView.boundsDidChangeNotification], object: clip, delivery: .duringPost
            ) { [weak self] in self?.updatePill() }
        }
    }

    /// Follows `model`'s card uploads from now on, in place of any timeline followed before; `nil` follows none and
    /// takes the pill away.
    package func follow(_ model: TimelineModel?) {
        self.model = model
        guard let model else {
            echoes = []
            surface?.uploads = nil
            return
        }
        let echoes = withObservationTracking {
            model.cardUploads
        } onChange: { [weak self, weak model] in
            MainActor.assumeIsolated {
                self?.reads.onNextTurn { [weak self, weak model] in
                    guard let self, let model, self.model === model else {
                        return
                    }
                    self.follow(model)
                }
            }
        }
        self.echoes = echoes
        updatePill()
    }

    /// An on-screen file already carries its own progress. Aggregates and off-screen files keep the composer summary.
    private func updatePill() {
        let running = echoes.filter {
            guard case .outgoing(let echo) = $0.content, case .uploading(_, _) = echo.phase else { return false }
            return true
        }
        if running.count == 1, let item = running.first, let timeline,
           let index = timeline.displayed.firstIndex(where: { $0.id == item.id }),
           index < timeline.table.numberOfRows,
           timeline.table.visibleRect.contains(timeline.table.rect(ofRow: index)) {
            surface?.uploads = nil
        } else {
            surface?.uploads = ComposerUploads(items: running)
        }
    }
}
