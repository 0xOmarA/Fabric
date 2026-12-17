package import AppKit
package import AVKit
package import FabricCallMedia
internal import FabricComponents
internal import FabricCore
internal import os

/// A window that plays one video or audio file in `AVPlayerView` (ES 1.5.4, 1.8.1).
///
/// The player reads a local file: the cache file of plain media or the decrypted temporary file of an encrypted
/// attachment, never a URL that carries credentials (C92). The window owns the file's plaintext and releases it
/// when it closes, after pausing the player, so decrypted bytes do not outlive the viewing. The player view uses
/// the system's inline controls, which are accessible and need no labels of Fabric's own.
package final class AVMediaViewerController: NSWindowController, NSWindowDelegate {
    package let player: AVPlayer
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
        playerView = AVPlayerView(frame: NativeMediaPreviewWindow.Kind.playback.frame)
        playerView.player = player
        playerView.controlsStyle = .inline
        let window = NativeMediaPreviewWindow(.playback, title: file.title, content: playerView)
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

extension AVMediaViewerController {
    /// Never send audio to the speakers from a suite bundle or an offscreen window.
    func startPlayback(for presentation: SurfacePresentation) {
        switch Self.playback(of: presentation, devices: SystemDeviceGate.standing(of: .main)) {
        case .plays: player.play()
        case .paused: break
        case .refused:
            Log.media.fault("a media viewer's player was refused the Mac's speakers: this process is not the shipping app")
        }
    }

    package static func playback(of presentation: SurfacePresentation, devices: SystemDeviceGate) -> ViewerPlayback {
        switch (presentation, devices) {
        case (.onScreen, .allowed): .plays
        case (.onScreen, .refused): .refused
        case (.offscreen, _): .paused
        }
    }
}

/// What a media viewer does with its player when it shows a file.
nonisolated package enum ViewerPlayback: Sendable, Equatable {
    /// It plays through the Mac's output device: on screen, in the shipping app.
    case plays
    /// It stays paused: off screen, where nothing is shown or heard.
    case paused
    /// It stays paused and logs the refusal: on screen in a test process or a suite bundle.
    case refused
}
