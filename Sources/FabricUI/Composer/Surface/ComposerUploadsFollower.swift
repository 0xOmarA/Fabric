package import FabricPresentation
internal import Observation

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
    /// The re-reads of the followed timeline's uploads.
    private let reads = ModelTasks()
    /// The timeline model whose uploads the pill follows.
    package private(set) weak var model: TimelineModel?

    /// A follower that shows what it follows in `surface`'s pill.
    package init(surface: ComposerSurfaceView) {
        self.surface = surface
    }

    /// Follows `model`'s card uploads from now on, in place of any timeline followed before; `nil` follows none and
    /// takes the pill away.
    package func follow(_ model: TimelineModel?) {
        self.model = model
        guard let model else {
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
        surface?.uploads = ComposerUploads(items: echoes)
    }
}
