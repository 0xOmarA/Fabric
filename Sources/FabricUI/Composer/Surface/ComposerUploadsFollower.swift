internal import AppKit
internal import FabricCore
package import FabricPresentation
internal import FabricSync

/// Keeps a card's upload status on the uploads sent from that card (DESIGN.md 3.11.8: the status stays while any upload
/// from the card runs): the shown timeline's `cardUploads`, given to its message box again at each of their changes.
/// It reads the model's uploads rather than the rows the table shows, which leave them out while the window is away from
/// the live end (scrolled far back, a search result, a permalink). The conversation's pane and the thread card each
/// keep one for their own box.
///
/// ```swift
/// let uploads = ComposerUploadsFollower(surface: composerSurface)
/// uploads.follow(timeline.model) // nil takes the status away
/// ```
@MainActor
package final class ComposerUploadsFollower {
    /// The message box whose status shows the uploads.
    private weak var surface: ComposerSurfaceView?
    /// The timeline can already be reporting an upload in a visible file card.
    private weak var timeline: TimelineViewController?
    private var echoes: [TimelineItem] = []
    /// The re-reads of the followed timeline's uploads.
    private let reads = ModelTasks()
    /// The timeline model whose uploads the status follows.
    package private(set) weak var model: TimelineModel?

    /// Shows progress for the files sent from this message box.
    package init(surface: ComposerSurfaceView, timeline: TimelineViewController? = nil) {
        self.surface = surface
        self.timeline = timeline
        timeline?.uploadVisibilityChanged = { [weak self] in self?.updateStatus() }
    }

    /// Follows `model`'s card uploads from now on, in place of any timeline followed before; `nil` follows none and
    /// takes the status away.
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
        updateStatus()
    }

    /// An on-screen file already carries its own progress. Aggregates and off-screen files keep the composer summary.
    private func updateStatus() {
        if let timeline, let surface, surface.showingSubmittedFiles, let composer = surface.composer,
           !composer.recordingTransactions.isEmpty, composer.queuedSends.allSatisfy({ $0.attachments.isEmpty }) {
            func submitted(_ row: TimelineItem) -> Bool {
                guard case .item(.outgoing(let transaction)) = row.id else { return false }
                return composer.recordingTransactions.contains(transaction)
            }
            if timeline.displayed.contains(where: submitted) {
                surface.fileRowAppeared()
            }
        }
        if echoes.count == 1, let item = echoes.first, let timeline, carriesProgress(item, in: timeline) {
            surface?.uploads = nil
        } else {
            surface?.uploads = ComposerUploads(items: echoes)
        }
    }

    /// An upload at the live end can arrive one frame before its row. Avoid inserting a
    /// temporary caption in that frame. A send into another thread still needs its summary.
    private func carriesProgress(_ item: TimelineItem, in timeline: TimelineViewController) -> Bool {
        guard let index = timeline.displayed.firstIndex(where: { $0.id == item.id }), index < timeline.table.numberOfRows else {
            return timeline.followsLiveEdge && model?.echoes.contains { $0.id == item.id } == true
        }
        return Self.showsEntireRow(index, in: timeline)
    }

    private static func showsEntireRow(_ index: Int, in timeline: TimelineViewController) -> Bool {
        let row = timeline.table.rect(ofRow: index)
        let visible = timeline.scrollView.contentView.documentVisibleRect.insetBy(dx: 0, dy: -1)
        return row.height > 0 && row.minY >= visible.minY && row.maxY <= visible.maxY
    }
}
