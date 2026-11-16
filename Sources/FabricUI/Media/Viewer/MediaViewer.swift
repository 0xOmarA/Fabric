package import AppKit
package import AVFoundation
internal import AVKit
internal import FabricCallMedia
package import FabricCore
internal import FabricMedia
package import FabricPresentation
internal import FabricStrings

/// What the window gives the media viewer: the picture each row already draws, the original on request, the actions
/// that act on a picture, and whether a call is connected.
@MainActor
package protocol MediaViewerSource: AnyObject {
    /// The picture the row of `item` draws now (its thumbnail), shown at once while the original loads; nil when no row
    /// draws one.
    func preview(of item: MediaViewerItem) -> CGImage?
    /// The original of `item`, fetched at the person's priority, with `progress` told how far it has come; the caller
    /// closes the file.
    func original(of item: MediaViewerItem, progress: @escaping @MainActor (MediaViewerProgress) -> Void) async -> Result<OpenedFile, MediaOpenFailure>
    /// Performs `action` on `item`, from `control`.
    func perform(_ action: MediaViewerAction, on item: MediaViewerItem, from control: NSView)
    /// Whether the window can carry `action` out at all: a control it cannot honour is not shown.
    func offers(_ action: MediaViewerAction) -> Bool
    /// Whether a call is connected now, so a video opens paused.
    var callConnected: Bool { get }
    /// The player of the video file at `url` (tests give one without sound).
    func player(for url: URL) -> AVPlayer
    /// Whether this process may play through the Mac's speakers at all: only the shipping app (`SystemDeviceGate`); a test
    /// process or a suite bundle never does, so its videos stay paused.
    var speakersAllowed: Bool { get }
}

extension MediaViewerSource {
    /// The system's player of the file, with the file's own sound.
    package func player(for url: URL) -> AVPlayer {
        AVPlayer(url: url)
    }

    /// The process's standing: the shipping app only.
    package var speakersAllowed: Bool {
        SystemDeviceGate.standing(of: .main) == .allowed
    }
}

/// What the viewer asks the window to do with a picture.
nonisolated package enum MediaViewerAction: Sendable, Equatable {
    /// Save… through the save panel.
    case save
    /// Copy the picture.
    case copy
    /// Share through the system's share menu.
    case share
    /// Close the viewer and show the message in its conversation.
    case showInConversation
    /// Open the original in Preview (an image) or QuickTime Player (a video).
    case openInApp
}

/// The media viewer of one window (DESIGN.md C71): Fabric's own view over the window's content, never a separate window
/// or a sheet. It opens at once with the picture the row already draws and asks for the original, showing its progress;
/// it pages through the conversation's pictures, zooms, plays a video in place, and closes with Escape, ⌘W, Close or a
/// click on the backdrop, giving the keyboard back to the view that had it.
///
/// While it shows, the field lists only the viewer to assistive applications (`FieldView.accessibilityChildren()`), and
/// no key reaches the window behind it except the menus' key equivalents it does not take itself.
///
/// ```swift
/// MediaViewer.show(sequence, in: window, source: self)
/// ```
@MainActor
package final class MediaViewer {
    /// The viewer showing in each window.
    private static var shown: [ObjectIdentifier: MediaViewer] = [:]

    /// The view.
    package let view: MediaViewerView
    /// The pictures and the shown one.
    package private(set) var sequence: MediaViewerSequence
    /// What the window gives.
    private weak var source: (any MediaViewerSource)?
    /// The window.
    private weak var window: NSWindow?
    /// The responder that had the keyboard before, given back on close.
    private weak var previousResponder: NSResponder?
    /// The keyboard monitor.
    private var monitor: Any?
    /// The fetch of the shown picture's original.
    private var loading: Task<Void, Never>?
    /// Counts loads, so a late answer for a picture no longer shown is dropped.
    private var generation = 0
    /// The file the shown picture plays from (a video), released when it changes or the viewer closes.
    private var openFile: OpenedFile?
    /// The player of a shown video.
    private(set) var playerView: AVPlayerView?
    /// Whether a video plays now (nil without a video): its rate is not zero.
    package var videoPlays: Bool? {
        playerView?.player.map { $0.rate != 0 }
    }
    /// Whether a shown video's sound is on (nil without a video): not muted, at the file's own volume.
    package var videoSoundOn: Bool? {
        playerView?.player.map { !$0.isMuted && $0.volume > 0 }
    }
    /// Whether the viewer still shows.
    package private(set) var isShown = false
    /// Hears the close, once.
    private var onClose: () -> Void

    /// A viewer of `sequence` in `window`.
    private init(sequence: MediaViewerSequence, window: NSWindow, source: any MediaViewerSource, onClose: @escaping () -> Void) {
        view = MediaViewerView()
        self.sequence = sequence
        self.source = source
        self.window = window
        self.onClose = onClose
    }

    /// The viewer showing in `window`, if one shows.
    package static func showing(in window: NSWindow?) -> MediaViewer? {
        window.flatMap { shown[ObjectIdentifier($0)] }
    }

    /// Shows `sequence` over `window`'s content, its shown picture first; `onClose` hears the close. Nil without a
    /// content view. A viewer already showing in the window closes first.
    @discardableResult
    package static func show(
        _ sequence: MediaViewerSequence, in window: NSWindow, source: any MediaViewerSource, onClose: @escaping () -> Void = {}
    ) -> MediaViewer? {
        guard let content = window.contentView else {
            return nil
        }
        showing(in: window)?.close()
        let viewer = MediaViewer(sequence: sequence, window: window, source: source, onClose: onClose)
        viewer.previousResponder = Self.owner(of: window.firstResponder)
        viewer.view.frame = content.bounds
        viewer.view.autoresizingMask = [.width, .height]
        content.addSubview(viewer.view, positioned: .above, relativeTo: nil)
        viewer.isShown = true
        shown[ObjectIdentifier(window)] = viewer
        viewer.view.onCommand = { [weak viewer] command in viewer?.perform(command) }
        viewer.monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { [weak viewer] event in
            guard let viewer, event.windowNumber == window.windowNumber else {
                return event
            }
            return viewer.key(event) ? nil : event
        }
        content.layoutSubtreeIfNeeded()
        viewer.showCurrent()
        window.makeFirstResponder(viewer.view)
        AccessibilityNotificationIsland.post(.created, for: viewer.view)
        return viewer
    }

    /// The responder to give the keyboard back to for `responder`: a text field's, not the field editor it edits
    /// through.
    private static func owner(of responder: NSResponder?) -> NSResponder? {
        if let editor = responder as? NSTextView, editor.isFieldEditor, let field = editor.delegate as? NSResponder {
            return field
        }
        return responder
    }

    // MARK: Commands

    /// Carries out a control's command.
    package func perform(_ command: MediaViewerCommand) {
        switch command {
        case .close: close()
        case .previous: page { $0.previous() }
        case .next: page { $0.next() }
        case .zoomIn: view.picture.zoomIn()
        case .zoomOut: view.picture.zoomOut()
        case .actualSize: view.picture.actualSize()
        case .zoomToFit:
            if view.picture.zoom?.isFitted ?? true {
                view.picture.actualSize()
            } else {
                view.picture.zoomToFit()
            }
        case .tryAgain: load()
        case .save: act(.save, from: view.saveButton)
        case .copy: act(.copy, from: view.copyButton)
        case .share: act(.share, from: view.shareButton)
        case .more: showMoreMenu()
        }
    }

    /// Asks the window to act on the shown picture.
    private func act(_ action: MediaViewerAction, from control: NSView) {
        source?.perform(action, on: sequence.current, from: control)
        if action == .showInConversation {
            close()
        }
    }

    /// Moves to another picture.
    private func page(_ move: (inout MediaViewerSequence) -> Bool) {
        var moved = sequence
        guard move(&moved) else {
            return
        }
        sequence = moved
        showCurrent()
        AccessibilityNotificationIsland.post(.layoutChanged, for: view)
    }

    /// The picture whose message was removed leaves; the viewer shows the next one, or closes when none is left.
    package func remove(_ event: EventId) {
        guard sequence.items.contains(where: { $0.id == event }) else {
            return
        }
        let wasShown = sequence.current.id == event
        guard let left = sequence.removing(event) else {
            close()
            return
        }
        sequence = left
        if wasShown {
            showCurrent()
        }
    }

    /// Takes a key: Escape and ⌘W close; ← and → page, or pan while the picture overfills (⌥← and ⌥→ then page); ↑ and
    /// ↓ pan; ⌘+, ⌘−, ⌘0 and ⌘9 zoom; Space plays and pauses a video. Other keys without ⌘ stay with the viewer; menu
    /// shortcuts still reach the menus.
    package func key(_ event: NSEvent) -> Bool {
        let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
        let characters = event.charactersIgnoringModifiers ?? ""
        if modifiers.contains(.command) {
            switch characters {
            case "w": close()
            case "+", "=": perform(.zoomIn)
            case "-": perform(.zoomOut)
            case "0": perform(.actualSize)
            case "9": view.picture.zoomToFit()
            default: return false
            }
            return true
        }
        let overfills = view.picture.zoom?.overfills ?? false
        switch characters.unicodeScalars.first.map({ Int($0.value) }) {
        case 0x1B:
            close()
        case NSLeftArrowFunctionKey:
            if overfills && !modifiers.contains(.option) {
                view.picture.pan(by: CGVector(dx: -40, dy: 0))
            } else {
                perform(.previous)
            }
        case NSRightArrowFunctionKey:
            if overfills && !modifiers.contains(.option) {
                view.picture.pan(by: CGVector(dx: 40, dy: 0))
            } else {
                perform(.next)
            }
        case NSUpArrowFunctionKey:
            view.picture.pan(by: CGVector(dx: 0, dy: -40))
        case NSDownArrowFunctionKey:
            view.picture.pan(by: CGVector(dx: 0, dy: 40))
        case 0x20:
            togglePlayback()
        default:
            // Tab and Shift-Tab move among the viewer's controls; nothing else reaches the window behind.
            return characters != "\t" && characters != "\u{19}"
        }
        return true
    }

    // MARK: Showing a picture

    /// Shows the current picture: its preview at once, then its original.
    private func showCurrent() {
        releasePlayer()
        let item = sequence.current
        view.shareButton.isHidden = !(source?.offers(.share) ?? false)
        view.show(
            item, preview: source?.preview(of: item), position: sequence.index + 1, count: sequence.items.count, hasPrevious: sequence.hasPrevious,
            hasNext: sequence.hasNext)
        load()
    }

    /// Asks for the original of the shown picture and shows it when it arrives; a late answer for a picture no longer
    /// shown, or after the viewer closed, is released.
    private func load() {
        loading?.cancel()
        generation += 1
        let current = generation
        let item = sequence.current
        view.update(.loading(.waiting))
        guard let source else {
            return
        }
        loading = Task { [weak self] in
            let result = await source.original(of: item) { [weak self] progress in
                guard let self, self.generation == current, self.isShown else {
                    return
                }
                self.view.update(.loading(progress))
            }
            guard let self, self.generation == current, self.isShown else {
                if case .success(let file) = result {
                    file.close()
                }
                return
            }
            self.arrived(result, for: item)
        }
    }

    /// The original arrived, or did not.
    private func arrived(_ result: Result<OpenedFile, MediaOpenFailure>, for item: MediaViewerItem) {
        switch result {
        case .failure(let failure):
            view.update(.failed(reason: failure.explanation, canRetry: failure.mayHelpToRetry))
        case .success(let file):
            switch item.kind {
            case .image:
                // The bytes are read now and the file let go: a decrypted copy lives only as long as it is read.
                let data = file.url.flatMap { try? Data(contentsOf: $0) }
                file.close()
                guard let data, let image = NSImage(data: data) else {
                    view.update(.failed(reason: MediaOpenFailure.notAFile.explanation, canRetry: false))
                    return
                }
                view.showOriginal(image)
            case .video:
                guard let url = file.url else {
                    file.close()
                    view.update(.failed(reason: MediaOpenFailure.notAFile.explanation, canRetry: false))
                    return
                }
                openFile = file
                play(url)
            }
        }
    }

    /// Plays the video at `url` in place, with its sound, unless a call is connected.
    private func play(_ url: URL) {
        let player = AVPlayerView(frame: view.shownPictureFrame())
        player.controlsStyle = .floating
        player.player = source?.player(for: url) ?? AVPlayer(url: url)
        view.addSubview(player, positioned: .above, relativeTo: view.picture)
        playerView = player
        view.update(.shown)
        if source?.speakersAllowed == true, MediaViewerPlayback.start(callConnected: source?.callConnected ?? false) == .plays {
            player.player?.play()
        }
    }

    /// Space on a video.
    private func togglePlayback() {
        guard let player = playerView?.player else {
            return
        }
        if player.rate == 0 {
            player.play()
        } else {
            player.pause()
        }
    }

    /// Stops the video, if one plays, and lets its player and file go.
    private func releasePlayer() {
        playerView?.player?.pause()
        playerView?.player = nil
        playerView?.removeFromSuperview()
        playerView = nil
        openFile?.close()
        openFile = nil
    }

    // MARK: More

    /// The More menu: Show in Conversation, Open in Preview (or QuickTime Player), Save…, Copy, Share.
    package func moreMenu() -> NSMenu {
        let menu = NSMenu()
        let item = sequence.current
        let loaded = view.phase == .shown
        let entries: [(String, MediaViewerAction, Bool)] = [
            (MediaStrings.viewerShowInConversation, .showInConversation, true),
            (item.kind == .video ? MediaStrings.viewerOpenInQuickTime : MediaStrings.viewerOpenInPreview, .openInApp, loaded),
            (MediaStrings.viewerSave, .save, loaded),
            (MediaStrings.viewerCopy, .copy, loaded && item.kind == .image),
            (MediaStrings.viewerShare, .share, loaded),
        ]
        for (index, entry) in entries.enumerated() where !(entry.1 == .copy && item.kind != .image) && (source?.offers(entry.1) ?? false) {
            if index == 2 {
                menu.addItem(.separator())
            }
            let menuItem = NSMenuItem(title: entry.0, action: #selector(MoreTarget.chosen(_:)), keyEquivalent: "")
            menuItem.target = moreTarget
            menuItem.representedObject = MoreChoice(action: entry.1)
            menuItem.isEnabled = entry.2
            menu.addItem(menuItem)
        }
        menu.autoenablesItems = false
        return menu
    }

    /// The target of the More menu's items.
    private lazy var moreTarget = MoreTarget { [weak self] action in
        guard let self else {
            return
        }
        self.act(action, from: self.view.moreButton)
    }

    /// Pops the More menu up under its button.
    private func showMoreMenu() {
        let button = view.moreButton
        moreMenu().popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.maxY + 4), in: button)
    }

    // MARK: Closing

    /// Takes the viewer down, lets the original go and gives the keyboard back to the view that had it.
    package func close() {
        guard isShown else {
            return
        }
        isShown = false
        loading?.cancel()
        loading = nil
        releasePlayer()
        view.removeFromSuperview()
        if let monitor {
            NSEvent.removeMonitor(monitor)
        }
        monitor = nil
        if let window {
            if Self.shown[ObjectIdentifier(window)] === self {
                Self.shown[ObjectIdentifier(window)] = nil
            }
            let gone = (previousResponder as? NSView).map { responder in window.contentView.map { !responder.isDescendant(of: $0) } ?? true } ?? false
            window.makeFirstResponder(gone ? nil : previousResponder)
            if !gone, let element = previousResponder as? NSView {
                AccessibilityNotificationIsland.post(.focusedUIElementChanged, for: element)
            }
        }
        let listener = onClose
        onClose = {}
        listener()
    }
}

/// A More menu item's choice.
private final class MoreChoice: NSObject {
    /// The action.
    let action: MediaViewerAction

    /// A choice of `action`.
    init(action: MediaViewerAction) {
        self.action = action
    }
}

/// The More menu's target.
@MainActor
private final class MoreTarget: NSObject {
    /// Hears the choice.
    let onChoose: (MediaViewerAction) -> Void

    /// A target that hands every choice to `onChoose`.
    init(_ onChoose: @escaping (MediaViewerAction) -> Void) {
        self.onChoose = onChoose
    }

    /// An item was chosen.
    @objc func chosen(_ sender: NSMenuItem) {
        guard let choice = sender.representedObject as? MoreChoice else {
            return
        }
        onChoose(choice.action)
    }
}

extension MediaOpenFailure {
    /// Whether asking again may help: a network failure, a file not ready yet, a full disk; not a damaged, undecryptable,
    /// missing or web file.
    var mayHelpToRetry: Bool {
        switch self {
        case .unavailable(let failure):
            switch failure {
            case .network, .notYetUploaded, .awaitingUserAction, .storage: true
            case .tooLarge, .hashMismatch, .decryptionFailed, .unsupportedFormat, .tooManyPixels: false
            }
        case .interrupted: true
        case .noSource, .undecryptable, .notAFile, .unmarked, .webContent: false
        }
    }
}
