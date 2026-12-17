internal import AppKit
package import FabricCore
package import FabricPresentation

/// Owns the account's standalone previews until they close. Each window owns its
/// plaintext and releases it on close, including on redaction or account removal.
package final class MediaViewing {
    private let opener: MediaOpener
    private let presentation: SurfacePresentation
    private var closed = false
    private var shown: [(event: EventId, window: NSWindowController)] = []

    package init(opener: MediaOpener, presentation: SurfacePresentation) {
        self.opener = opener
        self.presentation = presentation
    }

    package var quickLookShown: [QuickLookWindowController] {
        shown.compactMap { $0.window as? QuickLookWindowController }
    }

    package var quickLookWindows: Int { quickLookShown.count }
    package var playerWindows: Int { shown.count - quickLookWindows }
    package var shownEvents: [EventId] { shown.map(\.event) }

    package func open(_ entry: MediaItem) async -> MediaViewingOutcome {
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
        let onClose: (NSWindowController) -> Void = { [weak self] controller in
            self?.shown.removeAll { $0.window === controller }
        }
        let window: NSWindowController? = switch entry.kind {
        case .video, .audio: AVMediaViewerController(file: file, onClose: onClose)
        case .image, .file, .sticker: QuickLookWindowController(file: file, onClose: onClose)
        }
        guard let window else {
            file.close()
            return .failed(.notAFile)
        }
        shown.append((entry.id, window))
        presentation.orderFront(window, as: .mediaViewer)
        (window as? AVMediaViewerController)?.startPlayback(for: presentation)
        return .shown
    }

    @discardableResult
    package func close(showing events: Set<EventId>) -> Int {
        let closing = shown.filter { events.contains($0.event) }
        for entry in closing { entry.window.window?.close() }
        return closing.count
    }

    package func closeAll() {
        closed = true
        for entry in shown { entry.window.window?.close() }
        shown.removeAll()
    }
}

package enum MediaViewingOutcome: Sendable, Equatable {
    case shown
    case failed(MediaOpenFailure)
    case closed
}
