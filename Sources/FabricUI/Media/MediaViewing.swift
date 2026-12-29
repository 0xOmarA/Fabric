internal import AppKit
package import FabricCore
package import FabricPresentation

/// Owns the account's standalone previews until they close. Each window owns its
/// plaintext and releases it on close, including on redaction or account removal.
package final class MediaViewing {
    private let opener: MediaOpener
    private let presentation: SurfacePresentation
    private var closed = false
    private var players: [(event: EventId, window: AVMediaViewerController)] = []
    package private(set) var quickLookShown: [QuickLookSeriesWindowController] = []

    package init(opener: MediaOpener, presentation: SurfacePresentation) {
        self.opener = opener
        self.presentation = presentation
    }

    package var quickLookWindows: Int { quickLookShown.count }
    package var playerWindows: Int { players.count }
    package var shownEvents: [EventId] {
        players.map(\.event) + quickLookShown.flatMap { $0.series.entries.map(\.id) }
    }

    /// Show the document at the time of the click. Waiting, retry and cancellation
    /// belong to that window, even if the person moves on to another conversation.
    package func preview(
        _ series: QuickLookSeries, time: TimeSource = .system,
        onOpened: @escaping () -> Void = {}, onFailure: @escaping (MediaOpenFailure) -> Void = { _ in },
        onRetry: @escaping () -> Void = {}
    ) {
        guard !closed else { return }
        for existing in quickLookShown where existing.resume(series) {
            presentation.orderFront(existing, as: .mediaViewer)
            return
        }
        let controller = QuickLookSeriesWindowController(series: series, time: time, open: { [opener] entry, progress in
            do throws(MediaOpenFailure) {
                return .success(try await opener.openToView(entry, progress: progress))
            } catch {
                return .failure(error)
            }
        }, onOpened: onOpened, onFailure: onFailure, onRetry: onRetry) { [weak self] closed in
            self?.quickLookShown.removeAll { $0 === closed }
        }
        guard let controller else {
            onFailure(.notAFile)
            return
        }
        quickLookShown.append(controller)
        presentation.orderFront(controller, as: .mediaViewer)
    }

    package func play(_ entry: MediaItem) async -> MediaViewingOutcome {
        guard !closed else { return .closed }
        let file: OpenedFile
        do {
            file = try await opener.openToView(entry)
        } catch {
            return closed ? .closed : .failed(error)
        }
        guard !closed else {
            file.close()
            return .closed
        }
        let controller = AVMediaViewerController(file: file) { [weak self] closed in
            self?.players.removeAll { $0.window === closed }
        }
        guard let controller else {
            file.close()
            return .failed(.notAFile)
        }
        players.append((entry.id, controller))
        presentation.orderFront(controller, as: .mediaViewer)
        controller.startPlayback(for: presentation)
        return .shown
    }

    /// A redacted document disappears from the current preview and its neighbours.
    package func close(showing events: Set<EventId>) {
        for entry in players where events.contains(entry.event) { entry.window.window?.close() }
        for controller in quickLookShown { controller.remove(events) }
    }

    package func closeAll() {
        closed = true
        for entry in players { entry.window.window?.close() }
        for controller in quickLookShown { controller.window?.close() }
    }
}

package enum MediaViewingOutcome: Sendable, Equatable {
    case shown
    case failed(MediaOpenFailure)
    case closed
}
