package import AppKit
package import AVKit
package import FabricCallMedia
internal import FabricCore
internal import os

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
///
/// A viewer's player plays through the Mac's output device, so it starts only on screen and only in the shipping app
/// (`SystemDeviceGate`, ES 1.6.6, E5): in a test process or a suite bundle a viewer shown on screen keeps its player
/// paused, the refusal is counted (`refusedPlays`) and a fault logged, so no test reaches the speakers whatever
/// presentation it was given. There is no default presentation: each owner says where its windows go.
package final class AVMediaViewers {
    /// The windows that are open.
    private var open: [ObjectIdentifier: AVMediaViewerController] = [:]
    /// Whether the windows reach the screen: off screen a viewer's window is made and kept, never ordered front, and its
    /// player does not play.
    private let presentation: SurfacePresentation
    /// Whether this process may play to the Mac's output device, read once from the process's main bundle.
    private let devices: SystemDeviceGate
    /// How many players stayed paused on screen because this process is not the shipping app.
    package private(set) var refusedPlays = 0

    /// A set of viewers with none open, shown as `presentation` says.
    package init(presentation: SurfacePresentation) {
        self.presentation = presentation
        devices = SystemDeviceGate.standing(of: .main)
    }

    /// What a viewer shown as `presentation` does with its player in a process whose device standing is `devices`: it
    /// plays only on screen in the shipping app.
    package static func playback(of presentation: SurfacePresentation, devices: SystemDeviceGate) -> ViewerPlayback {
        switch (presentation, devices) {
        case (.onScreen, .allowed): .plays
        case (.onScreen, .refused): .refused
        case (.offscreen, _): .paused
        }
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
        switch Self.playback(of: presentation, devices: devices) {
        case .plays:
            viewer.player.play()
        case .paused:
            break
        case .refused:
            refusedPlays += 1
            Log.media.fault("a media viewer's player was refused the Mac's speakers: this process is not the shipping app")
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

/// What a media viewer does with its player when it shows a file.
nonisolated package enum ViewerPlayback: Sendable, Equatable {
    /// It plays through the Mac's output device: on screen, in the shipping app.
    case plays
    /// It stays paused: off screen, where nothing is shown or heard.
    case paused
    /// It stays paused and the refusal is counted: on screen in a test process or a suite bundle.
    case refused
}
