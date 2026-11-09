package import AppKit
package import AVKit

/// A window that plays one video or audio file in `AVPlayerView` (ES 1.5.4, 1.8.1).
///
/// The player reads a local file: the cache file of plain media or the decrypted temporary file of an encrypted
/// attachment, never a URL that carries credentials (C92). The window owns the file's plaintext and releases it
/// when it closes, after pausing the player, so decrypted bytes do not outlive the viewing. The player view uses
/// the system's inline controls, which are accessible and need no labels of Fabric's own.
package final class AVMediaViewerController: NSWindowController, NSWindowDelegate {
    /// The player.
    package let player: AVPlayer
    /// The player view.
    package let playerView: AVPlayerView
    /// The file being played.
    private let file: OpenedFile
    /// Told when the window closed.
    private let onClose: (AVMediaViewerController) -> Void

    /// A viewer for `file`, whose local URL it plays; `onClose` hears about the close after the plaintext is
    /// released.
    package init?(file: OpenedFile, onClose: @escaping (AVMediaViewerController) -> Void) {
        guard let url = file.url else {
            return nil
        }
        self.file = file
        self.onClose = onClose
        player = AVPlayer(url: url)
        playerView = AVPlayerView(frame: NSRect(x: 0, y: 0, width: 640, height: 400))
        playerView.player = player
        playerView.controlsStyle = .inline
        let window = NSWindow(
            contentRect: playerView.frame, styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered,
            defer: true)
        window.title = file.title
        window.contentView = playerView
        window.isReleasedWhenClosed = false
        super.init(window: window)
        window.delegate = self
    }

    /// Controllers are built in code only.
    required init?(coder: NSCoder) {
        nil
    }

    /// The URL the player plays.
    package var playedURL: URL? {
        file.url
    }

    /// Pauses the player, releases the plaintext and reports the close.
    package func windowWillClose(_ notification: Notification) {
        player.pause()
        playerView.player = nil
        file.close()
        onClose(self)
    }
}

/// Opens video and audio files in viewer windows and keeps them alive until the user closes them, or until their owner
/// closes them all (`closeAll()`).
package final class AVMediaViewers {
    /// The windows that are open.
    private var open: [ObjectIdentifier: AVMediaViewerController] = [:]
    /// Whether the windows reach the screen: off screen a viewer's window is made and kept, never ordered front, and its
    /// player does not play.
    private let presentation: SurfacePresentation

    /// A set of viewers with none open, shown as `presentation` says.
    package init(presentation: SurfacePresentation = .onScreen) {
        self.presentation = presentation
    }

    /// How many viewer windows are open.
    package var count: Int {
        open.count
    }

    /// Opens a viewer for `file` and starts playing; a file with no local URL is released and not shown.
    @discardableResult
    package func show(_ file: OpenedFile) -> AVMediaViewerController? {
        let viewer = AVMediaViewerController(file: file) { [weak self] closed in
            self?.open[ObjectIdentifier(closed)] = nil
        }
        guard let viewer else {
            file.close()
            return nil
        }
        open[ObjectIdentifier(viewer)] = viewer
        presentation.orderFront(viewer, as: .mediaViewer)
        if case .onScreen = presentation {
            viewer.player.play()
        }
        return viewer
    }

    /// Closes every viewer window: each pauses its player and releases its plaintext.
    package func closeAll() {
        for viewer in Array(open.values) {
            viewer.window?.close()
        }
        open.removeAll()
    }
}
