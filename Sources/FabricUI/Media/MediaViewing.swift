internal import AppKit
package import FabricCore
package import FabricPresentation

/// Opens a gallery entry in the viewer that suits it (ES 1.8.1): video and audio play in `AVPlayerView`, images
/// and every other file show in Quick Look.
///
/// The decision is a function of the entry's kind only, and the sniffed content type decides nothing here:
/// whatever Quick Look cannot render it shows as a file with the system's own fallback, which is the "file row
/// with Quick Look" of ES 1.5.4. A failure comes back as a `MediaOpenFailure` for the caller to show; the
/// viewers never raise an alert of their own.
///
/// The viewers belong to one account. When it leaves (signed out or removed), `closeAll()` closes every window of
/// it, each releasing its decrypted file, and from then on nothing opens: a fetch that finishes later releases its
/// file and shows no window.
///
/// ```swift
/// let viewing = MediaViewing(opener: MediaOpener(files: repository), presentation: services.presentation)
/// if case .failed(let failure) = await viewing.open(entry) { show(failure) }
/// ```
package final class MediaViewing {
    /// Fetches the original.
    private let opener: MediaOpener
    /// Quick Look.
    private let quickLook: QuickLookPresenter
    /// The video and audio windows.
    private let players: AVMediaViewers
    /// Whether `closeAll()` ran: nothing opens any more.
    private var closed = false
    /// The window of each file shown, with its message, while the window lives.
    private var shown: [ShownMedia] = []

    /// Viewing over `opener`, with its own Quick Look windows and player windows, which reach the screen as
    /// `presentation` says; there is no default, so no owner puts a viewer on screen, or a player on the speakers, by
    /// omission.
    package init(opener: MediaOpener, presentation: SurfacePresentation) {
        self.opener = opener
        quickLook = QuickLookPresenter(presentation: presentation)
        players = AVMediaViewers(presentation: presentation)
    }

    /// How many Quick Look windows are open.
    package var quickLookWindows: Int {
        quickLook.count
    }

    /// The Quick Look windows that are open, each with the file it shows: what the user closes to release it.
    package var quickLookShown: [QuickLookWindowController] {
        quickLook.windows
    }

    /// How many player windows are open.
    package var playerWindows: Int {
        players.count
    }

    /// The viewer an entry of `kind` opens in.
    package static func viewer(for kind: MediaKind) -> Viewer {
        switch kind {
        case .video, .audio: .player
        case .image, .file, .sticker: .quickLook
        }
    }

    /// Fetches the original of `entry` and shows it; the failure says why nothing was shown. Once the viewers were
    /// closed for good, the file fetched is released and nothing is shown.
    package func open(_ entry: GalleryEntry) async -> MediaViewingOutcome {
        guard !closed else {
            return .closed
        }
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
        let viewer = Self.viewer(for: entry.kind)
        let window: NSWindowController? =
            switch viewer {
            case .player: players.show(file)
            case .quickLook: quickLook.show(file)
            }
        if let window {
            shown.removeAll { $0.window == nil }
            shown.append(ShownMedia(event: entry.id, window: window))
        }
        return .shown(viewer)
    }

    /// The messages whose files a window shows now.
    package var shownEvents: [EventId] {
        shown.compactMap { $0.window == nil ? nil : $0.event }
    }

    /// Closes every window showing a file of one of `events`, messages someone deleted (DC 8.7): each releases its
    /// plaintext, so a decrypted copy is deleted with it. Returns how many closed.
    @discardableResult
    package func close(showing events: Set<EventId>) -> Int {
        let closing = shown.filter { events.contains($0.event) }.compactMap(\.window)
        for window in closing {
            window.window?.close()
        }
        shown.removeAll { $0.window == nil || events.contains($0.event) }
        return closing.count
    }

    /// Closes every Quick Look and player window for good (the account left): each releases its plaintext, and no
    /// later `open(_:)` shows anything.
    package func closeAll() {
        closed = true
        quickLook.closeAll()
        players.closeAll()
        shown.removeAll()
    }

    /// Which viewer showed a file.
    package enum Viewer: Sendable, Equatable {
        /// `AVPlayerView` in its own window.
        case player
        /// The Quick Look panel.
        case quickLook
    }
}

/// A window showing a message's file, held weakly: the window's presenter owns it until it closes.
private struct ShownMedia {
    /// The message.
    let event: EventId
    /// The window, nil once it closed.
    weak var window: NSWindowController?
}

/// How `MediaViewing.open(_:)` ended.
package enum MediaViewingOutcome: Sendable, Equatable {
    /// The file shows in this viewer.
    case shown(MediaViewing.Viewer)
    /// Nothing shows, for this reason, which the caller tells the user.
    case failed(MediaOpenFailure)
    /// The viewers were closed for good (the account left): nothing shows and nothing is said.
    case closed
}
