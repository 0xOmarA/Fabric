package import FabricPresentation

/// Opens a gallery entry in the viewer that suits it (ES 1.8.1): video and audio play in `AVPlayerView`, images
/// and every other file show in Quick Look.
///
/// The decision is a function of the entry's kind only, and the sniffed content type decides nothing here:
/// whatever Quick Look cannot render it shows as a file with the system's own fallback, which is the "file row
/// with Quick Look" of ES 1.5.4. A failure comes back as a `MediaOpenFailure` for the caller to show; the
/// viewers never raise an alert of their own.
///
/// ```swift
/// let viewing = MediaViewing(opener: MediaOpener(files: repository))
/// if case .failure(let failure) = await viewing.open(entry) { show(failure) }
/// ```
package final class MediaViewing {
    /// Fetches the original.
    private let opener: MediaOpener
    /// Quick Look.
    private let quickLook: QuickLookPresenter
    /// The video and audio windows.
    private let players: AVMediaViewers

    /// Viewing over `opener`, with its own Quick Look presenter and player windows.
    package init(opener: MediaOpener, quickLook: QuickLookPresenter = QuickLookPresenter(), players: AVMediaViewers = AVMediaViewers()) {
        self.opener = opener
        self.quickLook = quickLook
        self.players = players
    }

    /// The viewer an entry of `kind` opens in.
    package static func viewer(for kind: MediaKind) -> Viewer {
        switch kind {
        case .video, .audio: .player
        case .image, .file, .sticker: .quickLook
        }
    }

    /// Fetches the original of `entry` and shows it; the failure says why nothing was shown.
    package func open(_ entry: GalleryEntry) async -> Result<Viewer, MediaOpenFailure> {
        let file: OpenedFile
        do {
            file = try await opener.open(entry)
        } catch {
            return .failure(error)
        }
        let viewer = Self.viewer(for: entry.kind)
        switch viewer {
        case .player: players.show(file)
        case .quickLook: quickLook.show(file)
        }
        return .success(viewer)
    }

    /// Which viewer showed a file.
    package enum Viewer: Sendable, Equatable {
        /// `AVPlayerView` in its own window.
        case player
        /// The Quick Look panel.
        case quickLook
    }
}
